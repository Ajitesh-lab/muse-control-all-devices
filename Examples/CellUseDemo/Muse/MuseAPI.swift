// Portions translated from the Muse Gadget SDK (linux/src/musegadget/muse_api.py, commit 6a1630e),
// Copyright (c) Meta Platforms, Inc. and affiliates. Licensed under the Apache License, Version 2.0.
// Adapted from MuseDive for iPhone (Copyright 2026 notef, Apache-2.0). See NOTICE.

import Foundation

/// The two Muse web calls: find the user's Muse computer, and renew the sign-in.
struct MuseAPI: Sendable {
    static let userAgent = "skydive-ios/1.0"
    enum Computers { case found([MuseVM]), expired, unavailable }
    enum Renewal { case renewed(access: String, refresh: String), rejected, unavailable }

    private let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private func call(_ request: URLRequest) async -> (status: Int, json: [String: Any])? {
        guard let (data, response) = try? await http.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return (status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    private func request(_ record: MusePairingRecord, _ path: String, token: String) -> URLRequest? {
        guard let url = URL(string: MuseServerHosts.apiRoot(record.api_url_v2) + path) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    func computers(_ record: MusePairingRecord) async -> Computers {
        guard var request = request(record, "/fetch_vms", token: record.access_token) else { return .unavailable }
        request.setValue("1.0.0", forHTTPHeaderField: "X-API-Version")
        guard let reply = await call(request) else { return .unavailable }
        if reply.status == 401 { return .expired }
        guard reply.status == 200, let list = reply.json["vm_list"] as? [[String: Any]] else { return .unavailable }
        return .found(list.compactMap { entry in
            let url = (entry["vm_ws_url"] as? String) ?? (entry["vm_url"] as? String) ?? ""
            guard !url.isEmpty, let token = entry["vm_auth_token"] as? String, !token.isEmpty else { return nil }
            return MuseVM(vmId: entry["vm_id"] as? String ?? "", vmName: entry["vm_name"] as? String ?? "",
                          vmURL: url, vmAuthToken: token, isDefault: entry["default"] as? Bool ?? false)
        })
    }

    func renew(_ record: MusePairingRecord) async -> Renewal {
        let refresh = record.refresh_token.split(separator: ":").last.map(String.init) ?? record.refresh_token
        guard var request = request(record, "/device_token/refresh", token: "hatch_refresh:" + refresh) else { return .unavailable }
        var body = ["device_id": record.node_id]
        if let token = record.sdk_token, !token.isEmpty { body["sdk_token"] = token }
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let reply = await call(request) else { return .unavailable }
        if [400, 401, 403].contains(reply.status) { return .rejected }
        let fields = reply.json["payload"] as? [String: Any] ?? reply.json
        guard reply.status == 200, let access = fields["access_token"] as? String, !access.isEmpty,
              let next = fields["refresh_token"] as? String, !next.isEmpty else { return .unavailable }
        return .renewed(access: access, refresh: next)
    }
}
