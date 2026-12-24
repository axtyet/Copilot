//
//  ProxySupport.swift
//  mtsk
//
//  Created by Codex on 2026/5/6.
//

import Foundation

/// Provides proxy configuration for URLSession
enum ProxySupport {
    /// Creates a proxy configuration dictionary for URLSession
    static func proxyDictionary(for config: ProxyConfig) -> [String: Any]? {
        guard let hostAndPort = config.hostAndPort else { return nil }

        switch config.type {
        case .http, .https:
            return [
                "HTTPEnable": true,
                "HTTPProxy": hostAndPort.host,
                "HTTPPort": hostAndPort.port,
                "HTTPSEnable": true,
                "HTTPSProxy": hostAndPort.host,
                "HTTPSPort": hostAndPort.port
            ]
        case .socks5:
            return [
                "SOCKSEnable": true,
                "SOCKSProxy": hostAndPort.host,
                "SOCKSPort": hostAndPort.port
            ]
        }
    }

    /// Creates a URLSessionConfiguration with proxy settings
    static func configure(_ configuration: URLSessionConfiguration, with proxy: ProxyConfig?) {
        guard let proxy = proxy, let dict = proxyDictionary(for: proxy) else { return }
        configuration.setValue(dict, forKey: "connectionProxyDictionary")
    }
}

