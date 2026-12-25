package daemon

// tunDNSListen is where the core answers DNS in enhanced mode on macOS;
// the Linker Helper points the system's DNS at it (see compile.Options).
const tunDNSListen = "127.0.0.1:53"
