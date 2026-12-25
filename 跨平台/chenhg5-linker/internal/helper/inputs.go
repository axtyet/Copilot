package helper

import "log"

type preparedConfig struct {
	data    []byte
	release func() error
}

func (p *preparedConfig) close() {
	if p.release != nil {
		if err := p.release(); err != nil {
			log.Printf("linker helper: input cleanup: %v", err)
		}
		p.release = nil
	}
}
