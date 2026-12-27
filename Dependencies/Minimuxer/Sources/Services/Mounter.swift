//
//  Mounter.swift
//  Minimuxer
//
//  Original Rust Implementation by @jkcoxson
//  Swift Port created by Magesh K on 02/03/26.
//

import Foundation
import ZIPFoundation
internal import DeviceGatewayAPI
internal import MinimuxerCommon

final internal class Mounter {
    let deviceProvider: DeviceProvider
    var gateway: any DeviceGatewayAPI {
        deviceProvider.gateway
    }
    let proxyServer: UsbmuxdProxyServer
    let endpoint: DeviceEndpoint

    init(deviceProvider: DeviceProvider, proxyServer: UsbmuxdProxyServer, endpoint: DeviceEndpoint) {
        self.deviceProvider = deviceProvider
        self.proxyServer = proxyServer
        self.endpoint = endpoint
    }

    @discardableResult
    func mount(docsPath: String) async throws -> Bool {

        let path = docsPath.hasPrefix("file://") ? String(docsPath.dropFirst(7)) : docsPath
        let dmgDocsPath = (path.hasSuffix("/") ? String(path.dropLast()) : path) + "/DMG"
        try? FileManager.default.createDirectory(atPath: dmgDocsPath, withIntermediateDirectories: true)


        // Prerequisite: device must be reachable
        guard (try? await self.endpoint.ip()) != nil else {
            debugLog("[minimuxer] mounter: device IP not available")
            throw MinimuxerError.noDevice("Reachable device IP not found")
        }

        let isDDIMounted = try await self.gateway.isDDIMounted()
        if isDDIMounted {
            verboseLog("[minimuxer] mounter: DeveloperDiskImage is already mounted. Bypassing mount.")
            return false
        }

        // For lockdown path, fetch iOS version to dispatch pre-17 vs post-17
        var major = 17
        var versionStr: String? = nil
        if gateway.pairingFileType == .lockdown {
            let v = try await self.gateway.getLockdownValue(key: "ProductVersion")
            guard let firstComponent = v.split(separator: ".").first,
                  let parsedMajor = Int(firstComponent) else 
            {
                debugLog("[minimuxer] mounter: failed to parse major iOS version from ProductVersion '\(v)'")
                throw MinimuxerError.invalidProductVersion(v)
            }
            versionStr = v
            major = parsedMajor
        }

        try await performMount(major: major, iosVersion: versionStr, dmgDocsPath: dmgDocsPath)
        return true
    }

    private func performMount(major: Int, iosVersion: String?, dmgDocsPath: String) async throws {
        if major < 17, let iosVersion {
            // Pre-17: lockdown only — load DMG + signature, mount via imagemounter
            let (dmgData, sigData) = try await loadPre17Image(iosVersion: iosVersion, dmgDocsPath: dmgDocsPath)
            verboseLog("[minimuxer] Uploading and mounting image (dmg=\(dmgData.count) bytes, sig=\(sigData.count) bytes)...")
            try await self.gateway.mountDeveloperImage(image: dmgData, signature: sigData)
            verboseLog("[minimuxer] Successfully mounted the image")
        } else {
            // Post-17: both RP and lockdown use mountPersonalizedDdi.
            // IdeviceGateway handles the RP vs lockdown distinction internally.
            let (imageData, trustcacheData, manifestData) = try await loadPost17Image(dmgDocsPath: dmgDocsPath)
            debugLog(
                "[minimuxer] Mounting DDI " +
                "(image=\(imageData.count) bytes, " +
                "trustcache=\(trustcacheData.count) bytes, " +
                "manifest=\(manifestData.count) bytes)"
            )
            try await self.gateway.mountPersonalizedDdi(image: imageData, trustcache: trustcacheData, manifest: manifestData)
            verboseLog("[minimuxer] DDI mounted successfully")
        }
    }

    private func downloadData(from url: URL) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 180
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let msg = "HTTP \(http.statusCode) downloading \(url.absoluteString)"
                debugLog("[minimuxer] ERROR: \(msg)")
                throw MinimuxerError.downloadImage(msg)
            }
            guard !data.isEmpty else {
                let msg = "Empty response downloading \(url.absoluteString)"
                debugLog("[minimuxer] ERROR: \(msg)")
                throw MinimuxerError.downloadImage(msg)
            }
            return data
        } catch let err as MinimuxerError {
            throw err
        } catch {
            let msg = "Failed to download \(url.lastPathComponent) from \(url.absoluteString): \(error.localizedDescription)"
            debugLog("[minimuxer] ERROR: \(msg)")
            throw MinimuxerError.downloadImage(msg)
        }
    }

    private func getOrDownload(url: URL, localURL: URL, minBytes: Int = 1) async throws -> Data {
        if FileManager.default.fileExists(atPath: localURL.path),
           let cached = try? Data(contentsOf: localURL),
           cached.count >= minBytes {
            return cached
        }
        try? FileManager.default.removeItem(at: localURL)
        verboseLog("[minimuxer] Downloading \(localURL.lastPathComponent) (cellular enabled)...")
        let data = try await downloadData(from: url)
        guard data.count >= minBytes else {
            let msg = "Downloaded \(localURL.lastPathComponent) too small (\(data.count) bytes, expected >= \(minBytes))"
            debugLog("[minimuxer] ERROR: \(msg)")
            throw MinimuxerError.downloadImage(msg)
        }
        try data.write(to: localURL, options: .atomic)
        verboseLog("[minimuxer] Saved \(localURL.lastPathComponent) (\(data.count) bytes)")
        return data
    }

    func preDownloadPost17Image(docsPath: String) async throws {
        let path = docsPath.hasPrefix("file://") ? String(docsPath.dropFirst(7)) : docsPath
        let dmgDocsPath = (path.hasSuffix("/") ? String(path.dropLast()) : path) + "/DMG"
        try FileManager.default.createDirectory(atPath: dmgDocsPath, withIntermediateDirectories: true)
        _ = try await loadPost17Image(dmgDocsPath: dmgDocsPath)
    }

    private func loadPre17Image(iosVersion: String, dmgDocsPath: String) async throws -> (Data, Data) {
        let dmgURL = URL(fileURLWithPath: "\(dmgDocsPath)/\(iosVersion).dmg")
        let sigURL = URL(fileURLWithPath: "\(dmgDocsPath)/\(iosVersion).dmg.signature")
        verboseLog("[minimuxer] Pre17 DMG: \(dmgURL.path)")
        verboseLog("[minimuxer] Pre17 Signature: \(sigURL.path)")

        if !FileManager.default.fileExists(atPath: dmgURL.path) || !FileManager.default.fileExists(atPath: sigURL.path) {
            verboseLog("[minimuxer] Downloading iOS \(iosVersion) DMG...")
            guard let url = URL(string: MinimuxerConstants.pre17VersionsURL) else {
                throw MinimuxerError.downloadImage("Invalid pre-17 versions URL")
            }
            let data = try await downloadData(from: url)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                  let dmgUrlStr = json[iosVersion],
                  let dmgUrl = URL(string: dmgUrlStr) else 
            {
                debugLog("[minimuxer] ERROR: Unable to find iOS \(iosVersion) in DMG dictionary")
                throw MinimuxerError.downloadImage("Failed to find iOS \(iosVersion) DMG URL in versions dictionary")
            }

            let zipURL = URL(fileURLWithPath: "\(dmgDocsPath)/dmg.zip")
            let tmpURL = URL(fileURLWithPath: "\(dmgDocsPath)/tmp")
            defer {
                try? FileManager.default.removeItem(at: zipURL)
                try? FileManager.default.removeItem(at: tmpURL)
            }

            let zipData = try await downloadData(from: dmgUrl)
            try zipData.write(to: zipURL, options: .atomic)
            try? FileManager.default.removeItem(at: tmpURL)
            try FileManager.default.createDirectory(at: tmpURL, withIntermediateDirectories: true)
            try FileManager.default.unzipItem(at: zipURL, to: tmpURL)

            for item in try FileManager.default.contentsOfDirectory(atPath: tmpURL.path) {
                let itemURL = tmpURL.appendingPathComponent(item)
                let isDirectory = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                guard isDirectory, !item.contains("__MACOSX") else { continue }
                let dmgFile = itemURL.appendingPathComponent("DeveloperDiskImage.dmg")
                let sigFile = itemURL.appendingPathComponent("DeveloperDiskImage.dmg.signature")
                if FileManager.default.fileExists(atPath: dmgFile.path) 
                {
                    try? FileManager.default.removeItem(at: dmgURL)
                    try? FileManager.default.removeItem(at: sigURL)
                    try FileManager.default.moveItem(at: dmgFile, to: dmgURL)
                    try FileManager.default.moveItem(at: sigFile, to: sigURL)
                }
            }
        }

        verboseLog("[minimuxer] Reading pre-17 image files into memory")
        guard let dmgData = try? Data(contentsOf: dmgURL),
              let sigData = try? Data(contentsOf: sigURL) else 
        {
            debugLog("[minimuxer] ERROR: Unable to read developer disk image or signature files")
            throw MinimuxerError.mount(protocol: .lockdown, reason: "Unable to read pre-17 image files at: \(dmgURL.path)")
        }
        return (dmgData, sigData)
    }

    private func loadPost17Image(dmgDocsPath: String) async throws -> (Data, Data, Data) {
        let dir = URL(fileURLWithPath: dmgDocsPath)
        guard let imgURL = URL(string: MinimuxerConstants.ddiImageURL),
              let tcURL = URL(string: MinimuxerConstants.ddiTrustcacheURL),
              let mftURL = URL(string: MinimuxerConstants.ddiManifestURL) else 
        {
            debugLog("[minimuxer] ERROR: Invalid post-17 DDI URLs configured")
            throw MinimuxerError.downloadImage("Invalid post-17 DDI URLs configured")
        }

        let imageData = try await getOrDownload(url: imgURL, localURL: dir.appendingPathComponent("Image.dmg"), minBytes: 1_000_000)
        let trustcacheData = try await getOrDownload(url: tcURL, localURL: dir.appendingPathComponent("Image.dmg.trustcache"), minBytes: 64)
        let manifestData = try await getOrDownload(url: mftURL, localURL: dir.appendingPathComponent("BuildManifest.plist"), minBytes: 1_000)

        return (imageData, trustcacheData, manifestData)
    }
}
