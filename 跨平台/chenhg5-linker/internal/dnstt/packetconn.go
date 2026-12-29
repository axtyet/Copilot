// Package dnstt is the client of DNSTT, a tunnel carried in DNS queries
// and answers (David Fifield, https://www.bamsoftware.com/software/dnstt/,
// public domain under CC0 1.0; see THIRD-PARTY-NOTICES.md). Its dns,
// noise and turbotunnel packages are used as they are; the client, which
// dnstt ships as a program, is adapted here:
//
//   - queries go through an Exchange function (in Linker, a sing-box DNS
//     server: UDP, TCP, DoT, DoH or the network's own resolver) in place
//     of the client's own sockets;
//   - a Client gives one stream per Dial and is closed with its line; its
//     loops end with it;
//   - an idle session (no streams) is closed, so a line nobody uses sends
//     no queries.
//
// The far end, dnstt-server, forwards every stream to one TCP address:
// the tunnel carries another line (SOCKS5, SSH, Shadowsocks), which dials
// through it.
package dnstt

import (
	"bytes"
	"crypto/rand"
	"encoding/base32"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"time"

	"www.bamsoftware.com/git/dnstt.git/dns"
	"www.bamsoftware.com/git/dnstt.git/turbotunnel"
)

const (
	// How many bytes of random padding to insert into queries.
	numPadding = 3
	// In an otherwise empty polling query, insert even more random
	// padding, to reduce the chance of a cache hit.
	numPaddingForPoll = 8

	// With no data to send, poll at most this often, backing off to
	// maxPollDelay while nothing arrives.
	initPollDelay       = 500 * time.Millisecond
	maxPollDelay        = 10 * time.Second
	pollDelayMultiplier = 2.0

	// A limit on the number of empty poll requests we may send in a burst
	// as a result of receiving data.
	pollLimit = 16
)

// base32Encoding is a base32 encoding without padding.
var base32Encoding = base32.StdEncoding.WithPadding(base32.NoPadding)

// dnsPacketConn carries packets in DNS queries (upstream) and in the TXT
// answers to them (downstream), over transport, which takes whole DNS
// messages. It is dnstt-client's DNSPacketConn, closed with its done.
type dnsPacketConn struct {
	clientID turbotunnel.ClientID
	domain   dns.Name
	// pollChan has a value when a poll is due early: data arrived, so
	// more may be waiting.
	pollChan chan struct{}
	done     chan struct{}
	*turbotunnel.QueuePacketConn
}

func newDNSPacketConn(transport net.PacketConn, addr net.Addr, domain dns.Name) *dnsPacketConn {
	clientID := turbotunnel.NewClientID()
	c := &dnsPacketConn{
		clientID:        clientID,
		domain:          domain,
		pollChan:        make(chan struct{}, pollLimit),
		done:            make(chan struct{}),
		QueuePacketConn: turbotunnel.NewQueuePacketConn(clientID, 0),
	}
	go c.recvLoop(transport)
	go c.sendLoop(transport, addr)
	return c
}

// Close ends the loops and the queue; it does not close the transport.
func (c *dnsPacketConn) Close() error {
	select {
	case <-c.done:
	default:
		close(c.done)
	}
	return c.QueuePacketConn.Close()
}

// dnsResponsePayload extracts the downstream payload of a DNS response,
// encoded in the RDATA of a TXT answer for a name under domain. It returns
// nil when the response is not what the server sends.
func dnsResponsePayload(resp *dns.Message, domain dns.Name) []byte {
	if resp.Flags&0x8000 != 0x8000 {
		// QR != 1, this is not a response.
		return nil
	}
	if resp.Flags&0x000f != dns.RcodeNoError {
		return nil
	}
	if len(resp.Answer) != 1 {
		return nil
	}
	answer := resp.Answer[0]
	if _, ok := answer.Name.TrimSuffix(domain); !ok {
		// Not the name we are expecting.
		return nil
	}
	if answer.Type != dns.RRTypeTXT {
		return nil
	}
	payload, err := dns.DecodeRDataTXT(answer.Data)
	if err != nil {
		return nil
	}
	return payload
}

// nextPacket reads the next length-prefixed packet from r.
func nextPacket(r *bytes.Reader) ([]byte, error) {
	var n uint16
	if err := binary.Read(r, binary.BigEndian, &n); err != nil {
		return nil, err
	}
	p := make([]byte, n)
	_, err := io.ReadFull(r, p)
	if err == io.EOF {
		err = io.ErrUnexpectedEOF
	}
	return p, err
}

// recvLoop reads DNS responses from transport and queues the packets they
// carry, until the transport fails or c is closed.
func (c *dnsPacketConn) recvLoop(transport net.PacketConn) {
	var buf [4096]byte
	for {
		n, addr, err := transport.ReadFrom(buf[:])
		if err != nil {
			return
		}
		resp, err := dns.MessageFromWireFormat(buf[:n])
		if err != nil {
			continue
		}
		payload := dnsResponsePayload(&resp, c.domain)
		r := bytes.NewReader(payload)
		any := false
		for {
			p, err := nextPacket(r)
			if err != nil {
				break
			}
			any = true
			c.QueuePacketConn.QueueIncoming(p, addr)
		}
		// Data arrived: poll again soon, as more may be waiting.
		if any {
			select {
			case c.pollChan <- struct{}{}:
			default:
			}
		}
	}
}

// chunks breaks p into chunks of at most n bytes.
func chunks(p []byte, n int) [][]byte {
	var result [][]byte
	for len(p) > 0 {
		sz := min(len(p), n)
		result = append(result, p[:sz])
		p = p[sz:]
	}
	return result
}

var errTooLong = errors.New("dnstt: packet too long")

// query encodes p (or an empty poll) as a DNS query for a TXT record:
//
//	[8-byte ClientID][224+n][n bytes padding][len(p)][p]
//
// base32-encoded in labels under domain.
func (c *dnsPacketConn) query(p []byte) ([]byte, error) {
	if len(p) >= 224 {
		return nil, errTooLong
	}
	var buf bytes.Buffer
	buf.Write(c.clientID[:])
	n := numPadding
	if len(p) == 0 {
		n = numPaddingForPoll
	}
	buf.WriteByte(byte(224 + n))
	if _, err := io.CopyN(&buf, rand.Reader, int64(n)); err != nil {
		return nil, err
	}
	if len(p) > 0 {
		buf.WriteByte(byte(len(p)))
		buf.Write(p)
	}
	decoded := buf.Bytes()

	encoded := make([]byte, base32Encoding.EncodedLen(len(decoded)))
	base32Encoding.Encode(encoded, decoded)
	encoded = bytes.ToLower(encoded)
	labels := chunks(encoded, 63)
	labels = append(labels, c.domain...)
	name, err := dns.NewName(labels)
	if err != nil {
		return nil, err
	}
	var id uint16
	if err := binary.Read(rand.Reader, binary.BigEndian, &id); err != nil {
		return nil, err
	}
	query := &dns.Message{
		ID:    id,
		Flags: 0x0100, // QR = 0, RD = 1
		Question: []dns.Question{{
			Name:  name,
			Type:  dns.RRTypeTXT,
			Class: dns.ClassIN,
		}},
		// EDNS(0)
		Additional: []dns.RR{{
			Name:  dns.Name{},
			Type:  dns.RRTypeOPT,
			Class: 4096, // requester's UDP payload size
			TTL:   0,    // extended RCODE and flags
			Data:  []byte{},
		}},
	}
	return query.WireFormat()
}

// sendLoop sends queued packets, and polls when there are none, until c
// is closed. Polls back off while nothing arrives and come early when
// something does.
func (c *dnsPacketConn) sendLoop(transport net.PacketConn, addr net.Addr) {
	pollDelay := initPollDelay
	pollTimer := time.NewTimer(pollDelay)
	defer pollTimer.Stop()
	for {
		var p []byte
		outgoing := c.QueuePacketConn.OutgoingQueue(addr)
		pollTimerExpired := false
		// Prioritize sending an actual data packet from outgoing. Only
		// consider a poll when outgoing is empty.
		select {
		case <-c.done:
			return
		case p = <-outgoing:
		default:
			select {
			case <-c.done:
				return
			case p = <-outgoing:
			case <-c.pollChan:
			case <-pollTimer.C:
				pollTimerExpired = true
			}
		}

		if len(p) > 0 {
			// A data-carrying packet displaces one pending poll
			// opportunity, if any.
			select {
			case <-c.pollChan:
			default:
			}
		}

		if pollTimerExpired {
			// We're polling because it's been a while since we last
			// polled. Increase the poll delay.
			pollDelay = min(time.Duration(float64(pollDelay)*pollDelayMultiplier), maxPollDelay)
		} else {
			// We're sending an actual data packet, or we're polling in
			// response to a received packet. Reset the poll delay to
			// initial.
			if !pollTimer.Stop() {
				select {
				case <-pollTimer.C:
				default:
				}
			}
			pollDelay = initPollDelay
		}
		pollTimer.Reset(pollDelay)

		buf, err := c.query(p)
		if err != nil {
			continue
		}
		if _, err := transport.WriteTo(buf, addr); err != nil && errors.Is(err, net.ErrClosed) {
			return
		}
	}
}
