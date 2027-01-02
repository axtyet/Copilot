package api

// Summary codes say what a Change did, so an app can show it in the
// user's language: Change.summary_code, with its values in summary_args
// (names below). Change.summary is the same in English and stays for
// clients that do not know a code. The daemon writes the English text,
// the code and the values in one call, so they cannot drift apart.
const (
	SumAppFollow          = "app.follow"           // app
	SumAppRoute           = "app.route"            // app, via
	SumAppBlock           = "app.block"            // app; blocked when Linker is off
	SumAppUnblock         = "app.unblock"          // app
	SumAppBlockSync       = "app.block_sync"       // programs: how many are blocked now
	SumAppBlockClear      = "app.block_clear"      //
	SumConnClosed         = "conn.closed"          // id
	SumConnClosedAll      = "conn.closed_all"      //
	SumStatsSitesCleared  = "stats.sites_clear"    //
	SumCoreStarted        = "core.started"         // listen
	SumCoreStartedProxy   = "core.started_proxy"   // listen; the system proxy was turned on too
	SumCoreStopped        = "core.stopped"         //
	SumCoreStoppedProxy   = "core.stopped_proxy"   // the system proxy was turned off too
	SumDeviceFollow       = "device.follow"        // ip
	SumDeviceName         = "device.name"          // device, name
	SumDeviceRoute        = "device.route"         // ip, via
	SumGatewayOn          = "gateway.on"           // interfaces
	SumGatewayOff         = "gateway.off"          //
	SumLANGatewayOn       = "lan_gateway.on"       //
	SumGatewayPower       = "lan_gateway.power"    //
	SumLANGatewayOff      = "lan_gateway.off"      //
	SumGroupSelected      = "group.selected"       // group, member
	SumGroupSet           = "group.set"            // name
	SumGroupRemoved       = "group.removed"        // name
	SumGroupRenamed       = "group.renamed"        // name, to
	SumGroupAutoAdded     = "group.auto_added"     // name, group
	SumGroupMainAuto      = "group.main_auto"      // group, name
	SumListenerSet        = "listener.set"         // name, listen
	SumListenerRemoved    = "listener.removed"     // name
	SumSubRulesSet        = "subrules.set"         // name, count
	SumSubRulesRemoved    = "subrules.removed"     // name
	SumOverrideSet        = "override.set"         // name
	SumOverrideRemoved    = "override.removed"     // name
	SumOverrideEnabled    = "override.enabled"     // name
	SumOverrideDisabled   = "override.disabled"    // name
	SumOverrideMoved      = "override.moved"       // name, to
	SumModeSet            = "mode.set"             // mode
	SumNetPolicySet       = "netpolicy.set"        // name
	SumNetPolicyRemoved   = "netpolicy.removed"    // name
	SumNodesImported      = "nodes.imported"       // count
	SumNodesRemoved       = "nodes.removed"        // count
	SumNodesLocated       = "nodes.located"        //
	SumNickname           = "node.nickname"        // name, nickname
	SumNicknameCleared    = "node.nickname_clear"  // name
	SumViaSet             = "node.via"             // name, via
	SumViaDirect          = "node.via_direct"      // name
	SumChainAdded         = "chain.added"          // name, entry, exit
	SumChainAddedTo       = "chain.added_to"       // name, entry, exit, group: and put in the main group
	SumChainChanged       = "chain.changed"        // name, entry, exit
	SumChainRemoved       = "chain.removed"        // name
	SumProfileReplaced    = "profile.replaced"     //
	SumProfileValid       = "profile.valid"        //
	SumProfileClash       = "profile.clash"        //
	SumProfileSurge       = "profile.surge"        //
	SumRestoreValid       = "restore.valid"        //
	SumRestoreUnchanged   = "restore.unchanged"    //
	SumRestored           = "restore.done"         //
	SumRuleAdded          = "rule.added"           // rule, pos
	SumRuleAddedReplacing = "rule.added_replacing" // rule, pos, replaced
	SumRuleMoved          = "rule.moved"           // rule, to
	SumRuleRemoved        = "rule.removed"         // rule
	SumRuleReplaced       = "rule.replaced"        // index, old, rule
	SumRuleUnchanged      = "rule.unchanged"       // index
	SumRuleListAdded      = "rulelist.added"       // name, rules, kind, via
	SumRuleListAddedKind  = "rulelist.added_kind"  // name, kind, via
	SumRuleListsRemoved   = "rulelist.removed"     // names
	SumRuleListsUpdated   = "rulelist.updated"     //
	SumSettingsSaved      = "settings.saved"       //
	SumSettingsLoginOn    = "settings.login_on"    // saved; opens at login
	SumSettingsLoginOff   = "settings.login_off"   // saved; does not open at login
	SumSettingsUnchanged  = "settings.unchanged"   //
	SumSiteCategory       = "site.category"        // category, via
	SumSiteCategoryClear  = "site.category_clear"  // category
	SumSiteDomain         = "site.domain"          // domain, via
	SumSiteDomainClear    = "site.domain_clear"    // domain
	SumSiteList           = "site.list"            // list, via
	SumSiteListOff        = "site.list_off"        // list
	SumSiteFinal          = "site.final"           // via
	SumSubAdded           = "sub.added"            // name
	SumSubAddedNodes      = "sub.added_nodes"      // name, count
	SumSubChanged         = "sub.changed"          // name
	SumSubChangedRenamed  = "sub.changed_renamed"  // name, count
	SumSubRenamed         = "sub.renamed"          // name, to
	SumSubsRemoved        = "sub.removed"          // names
	SumLinesAll           = "lines.all"            // every line again
	SumLinesManual        = "lines.manual"         // only the lines added by hand
	SumLinesManualMoved   = "lines.manual_moved"   // node: ... and the main group moved to it
	SumLinesSub           = "lines.sub"            // name: only the lines of this subscription
	SumLinesSubMoved      = "lines.sub_moved"      // name, node
	SumLinesDeduped       = "lines.deduped"        // count: hand-added lines a subscription also serves, removed
	SumSubsUpdated        = "sub.updated"          //
	SumSysProxyOn         = "sysproxy.on"          // addr
	SumSysProxyOff        = "sysproxy.off"         //
	SumTUNOn              = "tun.on"               //
	SumTUNOff             = "tun.off"              //
	SumTUNFallback        = "tun.fallback"         //
	SumRuleAddedTemp      = "rule.added_temp"      // rule: a temporary rule, before the person's rules
	SumModuleAdded        = "module.added"         // name, rules
	SumModuleUpdated      = "module.updated"       // name, rules
	SumModuleEnabled      = "module.enabled"       // name
	SumModuleDisabled     = "module.disabled"      // name
	SumModuleRemoved      = "module.removed"       // name
	SumModuleSet          = "module.set"           // name
	SumTempExtended       = "temp.extended"        // subject, until
	SumTempRemoved        = "temp.removed"         // subject
)

// SumArgNewGroup is an optional value of any summary: the change made this
// policy group for the choice (the English text ends "(new group ...)").
// A Change's Selected, when set, likewise adds that a group now uses a
// line the change picked by itself ("; <group> now uses <member>").
const SumArgNewGroup = "new_group"

// SumArgUntil is an optional value of a summary: the change is temporary
// and ends at this time (RFC 3339); the English text ends "until ...".
const SumArgUntil = "until"

// Summaries lists every summary code with the names of its values.
var Summaries = map[string][]string{
	SumAppFollow: {"app"}, SumAppRoute: {"app", "via"},
	SumAppBlock: {"app"}, SumAppUnblock: {"app"}, SumAppBlockSync: {"programs"}, SumAppBlockClear: nil,
	SumConnClosed: {"id"}, SumConnClosedAll: nil, SumStatsSitesCleared: nil,
	SumCoreStarted: {"listen"}, SumCoreStartedProxy: {"listen"}, SumCoreStopped: nil, SumCoreStoppedProxy: nil,
	SumDeviceFollow: {"ip"}, SumDeviceRoute: {"ip", "via"}, SumDeviceName: {"device", "name"},
	SumGatewayOn: {"interfaces"}, SumGatewayOff: nil,
	SumLANGatewayOn: nil, SumLANGatewayOff: nil, SumGatewayPower: nil,
	SumGroupSelected: {"group", "member"}, SumGroupSet: {"name"}, SumGroupRemoved: {"name"}, SumGroupRenamed: {"name", "to"}, SumGroupAutoAdded: {"name", "group"}, SumGroupMainAuto: {"group", "name"},
	SumListenerSet: {"name", "listen"}, SumListenerRemoved: {"name"},
	SumSubRulesSet: {"name", "count"}, SumSubRulesRemoved: {"name"},
	SumOverrideSet: {"name"}, SumOverrideRemoved: {"name"}, SumOverrideEnabled: {"name"}, SumOverrideDisabled: {"name"}, SumOverrideMoved: {"name", "to"},
	SumModeSet:      {"mode"},
	SumNetPolicySet: {"name"}, SumNetPolicyRemoved: {"name"},
	SumNodesImported: {"count"}, SumNodesRemoved: {"count"}, SumNodesLocated: nil,
	SumNickname: {"name", "nickname"}, SumNicknameCleared: {"name"},
	SumViaSet: {"name", "via"}, SumViaDirect: {"name"},
	SumChainAdded: {"name", "entry", "exit"}, SumChainAddedTo: {"name", "entry", "exit", "group"}, SumChainChanged: {"name", "entry", "exit"}, SumChainRemoved: {"name"},
	SumProfileReplaced: nil, SumProfileValid: nil, SumProfileClash: nil, SumProfileSurge: nil,
	SumRestoreValid: nil, SumRestoreUnchanged: nil, SumRestored: nil,
	SumRuleAdded: {"rule", "pos"}, SumRuleAddedReplacing: {"rule", "pos", "replaced"},
	SumRuleMoved: {"rule", "to"}, SumRuleRemoved: {"rule"},
	SumRuleReplaced: {"index", "old", "rule"}, SumRuleUnchanged: {"index"},
	SumRuleListAdded: {"name", "rules", "kind", "via"}, SumRuleListAddedKind: {"name", "kind", "via"},
	SumRuleListsRemoved: {"names"}, SumRuleListsUpdated: nil,
	SumSettingsSaved: nil, SumSettingsLoginOn: nil, SumSettingsLoginOff: nil, SumSettingsUnchanged: nil,
	SumSiteCategory: {"category", "via"}, SumSiteCategoryClear: {"category"},
	SumSiteDomain: {"domain", "via"}, SumSiteDomainClear: {"domain"},
	SumSiteList: {"list", "via"}, SumSiteListOff: {"list"}, SumSiteFinal: {"via"},
	SumSubAdded: {"name"}, SumSubAddedNodes: {"name", "count"},
	SumSubChanged: {"name"}, SumSubChangedRenamed: {"name", "count"}, SumSubRenamed: {"name", "to"},
	SumSubsRemoved: {"names"}, SumSubsUpdated: nil,
	SumLinesAll: nil, SumLinesManual: nil, SumLinesManualMoved: {"node"}, SumLinesSub: {"name"}, SumLinesSubMoved: {"name", "node"}, SumLinesDeduped: {"count"},
	SumSysProxyOn: {"addr"}, SumSysProxyOff: nil,
	SumTUNOn: nil, SumTUNOff: nil, SumTUNFallback: nil,
	SumRuleAddedTemp: {"rule"},
	SumModuleAdded:   {"name", "rules"}, SumModuleUpdated: {"name", "rules"}, SumModuleEnabled: {"name"},
	SumModuleDisabled: {"name"}, SumModuleRemoved: {"name"}, SumModuleSet: {"name"}, SumTempExtended: {"subject", "until"}, SumTempRemoved: {"subject"},
	SumAssistantSaved: nil, SumAssistantKeySet: {"provider"}, SumAssistantKeyOK: {"provider"}, SumAssistantKeyRemoved: {"provider"},
}

// Summary codes of the AI assistant's settings (docs/assistant.md).
const (
	SumAssistantSaved      = "assistant.saved"       //
	SumAssistantKeySet     = "assistant.key_set"     // provider
	SumAssistantKeyOK      = "assistant.key_ok"      // provider: the key works (dry run)
	SumAssistantKeyRemoved = "assistant.key_removed" // provider
)

// Reason codes say which known problem an error, or a stored last_error,
// is: Error.reason_code (or last_error_code) with reason_args. The error
// code (error) stays the broad category that sets the CLI's exit code.
const (
	ReasonSubHTTP           = "sub.http"                   // status: an HTTP status code
	ReasonSubFormat         = "sub.format"                 //
	ReasonSubFormatHTML     = "sub.format_html"            // the address answered with a web page, not a subscription
	ReasonSubFormatJSON     = "sub.format_json"            // it answered with JSON (often a provider's notice)
	ReasonSubFormatEmpty    = "sub.format_empty"           // it answered with nothing
	ReasonSubNetwork        = "sub.network"                //
	ReasonSubExists         = "sub.exists"                 // name
	ReasonPortBusy          = "core.port_busy"             // addr
	ReasonSysProxyNA        = "sysproxy.na"                //
	ReasonSysProxyAdmin     = "sysproxy.admin"             // macOS lets only an administrator change it, and the Linker Helper cannot help
	ReasonSysProxyHelperOld = "sysproxy.helper_outdated"   // the same, and an update of the Linker Helper would help
	ReasonAdminCancelled    = "admin.cancelled"            // the UAC prompt was dismissed
	ReasonAdminRestarting   = "admin.restarting"           // an elevated Linker was launched
	ReasonHelperApproval    = "helper.approval"            // macOS: allow the Linker Helper in System Settings (opened)
	ReasonTUNOtherAccount   = "tun.other_account"          // Windows: enhanced mode runs for another account on this computer
	ReasonGroupInUse        = "group.in_use"               // name, count; details list the references
	ReasonGroupNotFound     = "group.not_found"            // name
	ReasonGroupAutoExists   = "group.auto_exists"          // name, group
	ReasonGroupFewLines     = "group.few_lines"            // group, count
	ReasonNodeNotFound      = "node.not_found"             // name
	ReasonChainNotFound     = "chain.not_found"            // name
	ReasonChainExists       = "chain.exists"               // name
	ReasonChainInUse        = "chain.in_use"               // name, count; details list the references
	ReasonNodeIsChain       = "node.is_chain"              // name
	ReasonViaCycle          = "node.via_cycle"             //
	ReasonRuleListFetch     = "rulelist.fetch"             //
	ReasonRuleListExists    = "rulelist.exists"            // name
	ReasonCoreNotRunning    = "core.not_running"           //
	ReasonVPNDenied         = "core.vpn_denied"            // phones: the person or the system did not allow the VPN
	ReasonVPNTimeout        = "core.vpn_timeout"           // phones: the VPN did not come up in time
	ReasonVPNHeld           = "core.vpn_held"              // iPhone: iOS turned the VPN off again (a Wi-Fi network where Linker is off)
	ReasonProfileConflict   = "profile.conflict"           //
	ReasonModuleFetch       = "module.fetch"               // the module's address could not be read
	ReasonModuleInvalid     = "module.invalid"             // it is not a module Linker can use
	ReasonSecretPlaceholder = "profile.secret_placeholder" // name: saved with a hidden secret it has no original for
	// Latency test failures (NodeDelay.error_code, core.Delay.error_code).
	ReasonDelayTimeout = "delay.timeout" // no answer in time
	ReasonDelayRefused = "delay.refused" // the server refused the connection
	ReasonDelayDNS     = "delay.dns"     // a name could not be resolved
	ReasonDelayTLS     = "delay.tls"     // the TLS handshake failed
	ReasonDelayClosed  = "delay.closed"  // the server closed the connection
	ReasonDelayFailed  = "delay.failed"  // another failure; error has the details
	// Connection failures (Request.error_code), as the core reports them
	// (core.ReasonConn*).
	ReasonConnTimeout     = "conn.timeout"     // no answer in time
	ReasonConnRefused     = "conn.refused"     // the server refused the connection
	ReasonConnDNS         = "conn.dns"         // a name could not be resolved
	ReasonConnTLS         = "conn.tls"         // the TLS handshake failed
	ReasonConnClosed      = "conn.closed"      // the connection was closed
	ReasonConnUnreachable = "conn.unreachable" // no route to the server
	ReasonConnFailed      = "conn.failed"      // another failure
	ReasonConnIPv6Off     = "conn.ipv6_off"    // refused: IPv6 is off and the address is public IPv6
	// Update download failures (UpdateInfo.download_error_code).
	ReasonUpdateNetwork  = "update.network"  // the download host could not be reached or the transfer broke off
	ReasonUpdateServer   = "update.server"   // the server answered with an error
	ReasonUpdateChecksum = "update.checksum" // the file did not match the release's SHA256SUMS
	// Settings refused.
	ReasonListenInvalid  = "settings.listen_invalid"   // setting, addr: not host:port with an IP host and a port 1-65535
	ReasonListenConflict = "settings.listen_conflict"  // setting, other, port: two of Linker's ports on one port number
	ReasonListenNotLocal = "settings.listen_not_local" // setting, addr: an extra port off loopback while LAN access is off
	ReasonLANAuth        = "settings.lan_auth"         // the LAN username or password is missing or not allowed (a colon in the username, too long, control characters)
	ReasonTUNStack       = "settings.tun_stack"        // value: not system, gvisor or mixed
	ReasonTUNMTU         = "settings.tun_mtu"          // value, min, max: out of range
	// fake_ip_filter refused: too many entries, one Linker cannot read, or
	// a rule-set: the profile does not have.
	ReasonFakeIPFilterTooMany = "settings.fake_ip_filter_too_many" // count, max
	ReasonFakeIPFilterEntry   = "settings.fake_ip_filter_entry"    // entry
	ReasonFakeIPFilterRuleSet = "settings.fake_ip_filter_rule_set" // entry, name
	// Encrypted backups.
	ReasonImportBackup          = "import.linker_backup"    // the file to import is a Linker backup: restore it instead
	ReasonBackupEncrypted       = "backup.encrypted"        // the backup is encrypted: give its passphrase
	ReasonBackupPassphrase      = "backup.passphrase"       // the passphrase does not open it
	ReasonBackupDamaged         = "backup.damaged"          // not an intact encrypted backup
	ReasonBackupNotApplied      = "backup.not_applied"      // detail (English): the restore changed nothing
	ReasonBackupPassphraseShort = "backup.passphrase_short" // min: fewer characters than that
	ReasonBackupNoPassphrase    = "backup.no_passphrase"    // no saved passphrase to encrypt with
	// WebDAV refusals: a 401 is the user name or password; a 403 is the
	// server refusing the request itself (a folder that takes no files, a
	// limit), not the password.
	ReasonWebDAVUnauthorized = "webdav.unauthorized"
	ReasonWebDAVForbidden    = "webdav.forbidden"
)

// Reasons lists every reason code with the names of its values.
var Reasons = map[string][]string{
	ReasonSubHTTP: {"status"}, ReasonSubFormat: nil, ReasonSubFormatHTML: nil, ReasonSubFormatJSON: nil, ReasonSubFormatEmpty: nil, ReasonSubNetwork: nil, ReasonSubExists: {"name"},
	ReasonPortBusy: {"addr"}, ReasonSysProxyNA: nil, ReasonSysProxyAdmin: nil, ReasonSysProxyHelperOld: nil, ReasonAdminCancelled: nil, ReasonAdminRestarting: nil, ReasonHelperApproval: nil, ReasonTUNOtherAccount: nil,
	ReasonGroupInUse: {"name", "count"}, ReasonGroupNotFound: {"name"}, ReasonGroupAutoExists: {"name", "group"}, ReasonGroupFewLines: {"group", "count"}, ReasonNodeNotFound: {"name"}, ReasonChainNotFound: {"name"}, ReasonChainExists: {"name"}, ReasonChainInUse: {"name", "count"}, ReasonNodeIsChain: {"name"},
	ReasonViaCycle: nil, ReasonRuleListFetch: nil, ReasonRuleListExists: {"name"},
	ReasonCoreNotRunning: nil, ReasonVPNDenied: nil, ReasonVPNTimeout: nil, ReasonVPNHeld: nil, ReasonProfileConflict: nil, ReasonSecretPlaceholder: {"name"}, ReasonModuleFetch: nil, ReasonModuleInvalid: nil,
	ReasonDelayTimeout: nil, ReasonDelayRefused: nil, ReasonDelayDNS: nil, ReasonDelayTLS: nil, ReasonDelayClosed: nil, ReasonDelayFailed: nil,
	ReasonConnTimeout: nil, ReasonConnRefused: nil, ReasonConnDNS: nil, ReasonConnTLS: nil, ReasonConnClosed: nil, ReasonConnUnreachable: nil, ReasonConnFailed: nil, ReasonConnIPv6Off: nil,
	ReasonUpdateNetwork: nil, ReasonUpdateServer: nil, ReasonUpdateChecksum: nil,
	ReasonListenInvalid: {"setting", "addr"}, ReasonListenConflict: {"setting", "other", "port"}, ReasonListenNotLocal: {"setting", "addr"}, ReasonLANAuth: nil,
	ReasonTUNStack: {"value"}, ReasonTUNMTU: {"value", "min", "max"},
	ReasonFakeIPFilterTooMany: {"count", "max"}, ReasonFakeIPFilterEntry: {"entry"}, ReasonFakeIPFilterRuleSet: {"entry", "name"},
	ReasonImportBackup: nil, ReasonBackupEncrypted: nil, ReasonBackupPassphrase: nil, ReasonBackupDamaged: nil, ReasonBackupNotApplied: {"detail"}, ReasonBackupPassphraseShort: {"min"}, ReasonBackupNoPassphrase: nil,
	ReasonWebDAVUnauthorized: nil, ReasonWebDAVForbidden: nil,
	ReasonAssistantNotSetup: nil, ReasonAssistantDisabled: nil, ReasonAssistantLANOff: nil, ReasonAssistantKeyInvalid: {"status"},
	ReasonAssistantProvider: {"status"}, ReasonAssistantNetwork: nil, ReasonAssistantBudget: {"budget"}, ReasonAssistantLimit: {"limit"},
	ReasonAssistantRefused: nil, ReasonAssistantBusy: nil, ReasonAssistantModelChanged: nil, ReasonAssistantPreviewStale: nil,
	ReasonAssistantProposalGone: {"status"}, ReasonAssistantSelfApply: nil, ReasonAssistantDelegate: nil,
	ReasonAssistantModelBad: {"model"}, ReasonAssistantModelMissing: {"model", "status", "detail"},
}

// Reason codes of the AI assistant (docs/assistant.md).
const (
	ReasonAssistantNotSetup     = "assistant.not_setup"     // no key or model yet
	ReasonAssistantDisabled     = "assistant.disabled"      // turned off
	ReasonAssistantLANOff       = "assistant.lan_off"       // not allowed on the LAN web page (lan_web)
	ReasonAssistantKeyInvalid   = "assistant.key_invalid"   // status: the model service refused the key
	ReasonAssistantProvider     = "assistant.provider"      // status: the model service answered with an error
	ReasonAssistantNetwork      = "assistant.network"       // the model service could not be reached
	ReasonAssistantBudget       = "assistant.budget"        // budget: this month's budget is used up
	ReasonAssistantLimit        = "assistant.limit"         // limit (optional): an answer reached a limit
	ReasonAssistantRefused      = "assistant.refused"       // the model declined
	ReasonAssistantBusy         = "assistant.busy"          // an answer is running
	ReasonAssistantModelChanged = "assistant.model_changed" // the chat used another model
	ReasonAssistantPreviewStale = "assistant.preview_stale" // settings changed since the dry run; the preview is new
	ReasonAssistantProposalGone = "assistant.proposal_gone" // status (optional): not pending any more
	ReasonAssistantSelfApply    = "assistant.self_apply"    // the assistant tried to apply its own proposal
	ReasonAssistantDelegate     = "assistant.delegate"      // Claude Code could not run, or a tool call came outside a turn
	ReasonAssistantModelBad     = "assistant.model_bad"     // model: Linker refused a model id (too long, or a character ids don't have)
	ReasonAssistantModelMissing = "assistant.model_missing" // model, status, detail: the model service has no model by that name
)

// SystemProxySuggestions is what to do about a system proxy that could not
// be set, by reason code: the error's suggestion, and the CLI's when a
// change reports it in SystemProxyReason.
var SystemProxySuggestions = map[string]string{
	ReasonSysProxyAdmin:     "turn on enhanced mode, which needs no system proxy; or use an administrator account, or turn off \"Require an administrator password to access system-wide settings\" in System Settings › Privacy & Security › Advanced",
	ReasonSysProxyHelperOld: "update the Linker Helper (turning enhanced mode on does it, or `linker helper update`), then try again: it can set the system proxy for you, in normal mode too",
}
