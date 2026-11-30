// The MIT License (MIT)
//
// Copyright (c) Eclypses, Inc.
//
// All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import Flutter
import UIKit
import Security
import Relay

public class MteRelayClientPlugin: NSObject, FlutterPlugin, FlutterStreamHandler, RelayStreamDelegate, RelayStreamResponseDelegate, RelayStreamCompletionDelegate, RelayServerSentEventDelegate {
    
    
    // MARK:  Class Variables
    var outputStreams: [String: OutputStream] = [:]
    private var methodChannel: FlutterMethodChannel?
    private var methodsChannel: FlutterMethodChannel?
    private var eventsChannel: FlutterEventChannel?
    private var eventSink: FlutterEventSink?
    private static let channelName = "mte_relay_client_plugin"
    private static let methodsChannelName = "mte_relay/methods"
    private static let eventsChannelName = "mte_relay/events"
    private var relay: Relay?
    /// What configureTls stored, with the identity setClientIdentity last applied; nil without TLS.
    private var tlsOptions: RelayTLSOptions?
    /// Results waiting on the one relay build in flight; main thread only.
    private var pendingInitializeResults: [FlutterResult] = []
    private var relaySseContextByStreamId: [String: (serverUrl: String, pathnamePrefix: String?)] = [:]
    /// Uploads and downloads in flight, by the operation id `startUpload`/`startDownload`
    /// returned. Cancelling the task stops the transfer and frees its pair.
    private var transferTasks: [String: Task<Void, Never>] = [:]
    private var activeUploadCount = 0
    private let transferLock = NSLock()
    // Per-stream SSE parser. The relay delivers raw SSE bytes; we parse them here so
    // the plugin emits one parsed `data` value per `sseData` event — the same
    // contract the Android plugin emits.

    // MARK: Register MethodCannel
    public static func register(with registrar: FlutterPluginRegistrar) {
        let instance = MteRelayClientPlugin()
        let methodChannel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
        let methodsChannel = FlutterMethodChannel(name: methodsChannelName, binaryMessenger: registrar.messenger())
        let eventsChannel = FlutterEventChannel(name: eventsChannelName, binaryMessenger: registrar.messenger())
        instance.methodChannel = methodChannel
        instance.methodsChannel = methodsChannel
        instance.eventsChannel = eventsChannel
        registrar.addMethodCallDelegate(instance, channel: methodChannel)
        registrar.addMethodCallDelegate(instance, channel: methodsChannel)
        eventsChannel.setStreamHandler(instance)
    }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }
    
    // MARK: RelayDelegates
    
    public func relayStreamResponse(from relayServerUrl: String, data: Data?, response: URLResponse?, error: Error?) {
        
        var pluginError: String? = nil
        guard let relayResponse = response as? HTTPURLResponse else {
            pluginError = "Unable to cast response to HTTPURLResponse"
            let tls = error.flatMap(Self.tlsErrorDetails)
            let args: [String: Any] = [
                "statusCode": tls?["statusCode"] ?? -1,
                "success": false,
                "headers": nil as [String:String]?,
                "relayError": error?.localizedDescription,
                "pluginError": pluginError,
                "reason": tls?["reason"] as Any
            ]
            DispatchQueue.main.async {
                self.methodChannel?.invokeMethod("relayStreamResponse", arguments: args)
            }
            // A transfer that failed before any response still ends, and Android says so on
            // the event stream too.
            var event: [String: Any] = [
                "type": "failed",
                "statusCode": -1,
                "message": (error?.localizedDescription ?? pluginError) as Any,
                "timestamp": ISO8601DateFormatter().string(from: Date())
            ]
            if let tls { event.merge(tls) { _, new in new } }
            emitEvent(event)
            return
        }
        let statusCode = relayResponse.statusCode
        let success = (statusCode >= 200 && statusCode < 300)
        var headers: [String: String] = [:]
        for (key, value) in relayResponse.allHeaderFields {
            if let keyString = key as? String, let valueString = value as? String {
                headers[keyString] = valueString
            } else {
                headers[key.description] = "\(value)" // Convert non-string values to string
            }
        }
        
        let args: [String: Any] = [
            "statusCode": statusCode,
            "success": success,
            "data": data,
            "headers": headers,
            "relayError": error?.localizedDescription,
            "pluginError": pluginError
        ]
        DispatchQueue.main.async {
            self.methodChannel?.invokeMethod("relayStreamResponse", arguments: args)
        }
        emitEvent([
            "type": success ? "response" : "failed",
            "statusCode": statusCode,
            "headers": headers,
            "message": error?.localizedDescription as Any,
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ])
    }
    
    // Get requestBodySgtream from Flutter
    public func getRequestBodyStream(outputStream: OutputStream) {
        let streamID = UUID().uuidString
        outputStreams[streamID] = outputStream
        DispatchQueue.main.async {
            self.methodChannel?.invokeMethod("getFileStream", arguments: streamID)
        }
    }
    
    public func relayResponse(success: Bool, responseStr: String, errorMessage: String?) {
        DispatchQueue.main.async {
            self.methodChannel?.invokeMethod("relayResponseMessage", arguments: "Relay Response: \(success) \(responseStr) \(errorMessage ?? "")");
        }
        emitEvent([
            "type": success ? "completed" : "failed",
            "message": "Relay Response: \(success) \(responseStr) \(errorMessage ?? "")",
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ])
    }
    
    public func streamCompletionPercentage(from relayServerUrl: String, bytesCompleted: Double, totalBytes: Double) {
        // Uploads only, as on Android. The library reports a download's bytes through this
        // same delegate, against a total of 0 because a framed response declares no length,
        // and they went out labelled uploadProgress.
        transferLock.lock()
        let uploading = activeUploadCount > 0
        transferLock.unlock()
        guard uploading else { return }
        let streamCompletionPercentage = totalBytes > 0 ? (bytesCompleted / totalBytes) : 0
        DispatchQueue.main.async {
            self.methodChannel?.invokeMethod("streamCompletionPercentage", arguments: streamCompletionPercentage);
        }
        emitEvent([
            "type": "uploadProgress",
            "bytesCompleted": Int(bytesCompleted),
            "totalBytes": Int(totalBytes),
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ])
    }

    private func emitEvent(_ event: [String: Any]) {
        DispatchQueue.main.async {
            self.eventSink?(event)
        }
    }

    private func relayNotInitializedResult(_ result: @escaping FlutterResult,
                                           operation: String) {
        result(
            FlutterError(
                code: "RELAY_NOT_INITIALIZED",
                message: "Relay is not initialized. Await MteRelayClient.initialize() before \(operation). RelayHttpClient does this on its first request.",
                details: nil
            )
        )
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
            
        case "getPlatformVersion":
            result("iOS " + UIDevice.current.systemVersion)
            
        case "initializeRelay", "initialize":
            initializeRelay(result)

        case "configureTls":
            configureTls(call.arguments, result)

        case "setClientIdentity":
            setClientIdentity(call.arguments, result)

        case "startUpload":
            if let args = call.arguments as? [String: Any]{
                guard let relay = relay else {
                    relayNotInitializedResult(result, operation: "startUpload")
                    return
                }
                relay.relayStreamDelegate = self
                relay.relayStreamResponseDelegate = self
                relay.relayStreamCompletionDelegate = self
                relayFileStreamUpload(args, relay, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "startDownload":
            if let args = call.arguments as? [String: Any] {
                guard let relay = relay else {
                    relayNotInitializedResult(result, operation: "startDownload")
                    return
                }
                relay.relayStreamResponseDelegate = self
                relayFileStreamDownload(args, relay, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "cancelOperation":
            if let args = call.arguments as? [String: Any],
               let operationId = args["operationId"] as? String {
                // An upload or download first; otherwise a stream. It looked only at
                // streams, so an upload's or download's id cancelled nothing.
                transferLock.lock()
                let task = transferTasks[operationId]
                transferLock.unlock()
                if let task {
                    task.cancel()
                    result(true)
                } else {
                    cancelStream(streamId: operationId, result)
                }
            } else {
                result(false)
            }

        case "startStream":
            if let args = call.arguments as? [String: Any] {
                guard let relay = relay else {
                    relayNotInitializedResult(result, operation: "startStream")
                    return
                }
                startStreamRequest(args, relay, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "cancelStream":
            if let args = call.arguments as? [String: Any],
               let streamId = args["streamId"] as? String {
                cancelStream(streamId: streamId, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "'streamId' is required", details: nil))
            }

        case "repair":
            if let args = call.arguments as? [String: Any] {
                guard let relay = relay else {
                    relayNotInitializedResult(result, operation: "repair")
                    return
                }
                rePair(args, relay, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "updateSettings":
            if let args = call.arguments as? [String: Any] {
                guard let relay = relay else {
                    relayNotInitializedResult(result, operation: "updateSettings")
                    return
                }
                adjustRelaySettings(args, relay, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "getSettings":
            if let args = call.arguments as? [String: Any] {
                getSettings(args, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "getKeepAliveDiagnostics":
            if let args = call.arguments as? [String: Any] {
                getKeepAliveDiagnostics(args, result)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "writeToStream":
            if let args = call.arguments as? [String: Any] {
                writeToStream(arguments: args, result)
            }else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "closeStream":
            if let args = call.arguments as? [String: Any] {
                closeStream(arguments: args, result)
            }else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            }

        case "enableFileLogging":
            enableFileLogging(call.arguments, result)

        case "readLogFile":
            readLogFile(result)

        case "clearLogFile":
            clearLogFile(result)
        default:
            result(FlutterMethodNotImplemented)
        }
    }





    private func getSettings(_ args: [String: Any], _ result: @escaping FlutterResult) {
        guard let relay else {
            relayNotInitializedResult(result, operation: "getSettings")
            return
        }
        guard let serverUrl = args["serverUrl"] as? String else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "'serverUrl' is required", details: nil))
            return
        }
        let pathnamePrefix = args["pathnamePrefix"] as? String

        Task {
            do {
                let settings = try await relay.relaySettings(serverUrl: serverUrl, pathnamePrefix: pathnamePrefix)
                result([
                    "minPairs": settings.minPairs,
                    "basePairs": settings.basePairs,
                    "maxPairs": settings.maxPairs,
                    "keepAliveIntervalSeconds": Int(settings.keepAliveInterval),
                    "acquisitionWaitTime": settings.acquisitionWaitTime
                ])
            } catch {
                result(FlutterError(code: "GET_SETTINGS_ERROR", message: error.localizedDescription, details: nil))
            }
        }
    }

    private func getKeepAliveDiagnostics(_ args: [String: Any], _ result: @escaping FlutterResult) {
        guard let relay else {
            relayNotInitializedResult(result, operation: "getKeepAliveDiagnostics")
            return
        }
        guard let serverUrl = args["serverUrl"] as? String else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "'serverUrl' is required.", details: nil))
            return
        }
        let pathnamePrefix = args["pathnamePrefix"] as? String

        Task {
            do {
                let settings = try await relay.relaySettings(serverUrl: serverUrl, pathnamePrefix: pathnamePrefix)
                let diagnostics = [
                    "serverUrl=\(serverUrl)",
                    "pathnamePrefix=\(pathnamePrefix ?? "<none>")",
                    "minPairs=\(settings.minPairs)",
                    "basePairs=\(settings.basePairs)",
                    "maxPairs=\(settings.maxPairs)",
                    "keepAliveIntervalSeconds=\(Int(settings.keepAliveInterval))",
                    "acquisitionWaitTime=\(settings.acquisitionWaitTime)"
                ].joined(separator: "\n")
                result(diagnostics)
            } catch {
                result(FlutterError(code: "KEEP_ALIVE_DIAGNOSTICS_ERROR", message: error.localizedDescription, details: nil))
            }
        }
    }

    private func startStreamRequest(_ args: [String: Any],
                                    _ relay: Relay,
                                    _ result: @escaping FlutterResult) {
        let pathnamePrefix = args["pathnamePrefix"] as? String
        guard let serverUrl = args["serverUrl"] as? String,
              let route = args["route"] as? String else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "'serverUrl' and 'route' are required", details: nil))
            return
        }

        guard let url = Self.requestURL(serverUrl: serverUrl, route: route) else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid serverUrl or route", details: nil))
            return
        }

        var request = URLRequest(url: url)
        // Honor the caller's method (default GET for backward-compatible SSE). The relay frame
        // encodes the logical method; the outer request to the proxy is always POST downstream.
        request.httpMethod = (args["method"] as? String) ?? "GET"
        if let headers = args["headers"] as? [String: String] {
            request.allHTTPHeaderFields = headers
        }

        // Carry an optional request body so a streaming request can POST (e.g. an AI prompt).
        // Dart sends the body as raw bytes under the single `body` key.
        if let body = args["body"] as? FlutterStandardTypedData, !body.data.isEmpty {
            request.httpBody = body.data
        }
        if request.httpBody != nil,
           let contentType = args["contentType"] as? String,
           request.value(forHTTPHeaderField: "Content-Type") == nil {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        let unencryptedHeaders = args["unencryptedHeaders"] as? [String]
        Task {
            do {
                let openResult = try await relay.openServerSentEventStream(
                    with: request,
                    unencryptedHeaders: unencryptedHeaders,
                    pathnamePrefix: pathnamePrefix,
                    timeout: nil
                )
                let streamId = openResult.streamId.uuidString
                relaySseContextByStreamId[streamId] = (serverUrl, pathnamePrefix)
                result(streamId)
            } catch {
                // Every request starts here, not just event streams. The details carry the
                // relay's code, reason and recovery outcome so Dart raises the same typed
                // RelayException Android does, instead of a bare PlatformException.
                result(FlutterError(code: "RELAY_ERROR",
                                    message: error.localizedDescription,
                                    details: relayErrorDetails(error)))
            }
        }
    }

    private func cancelStream(streamId: String,
                              _ result: @escaping FlutterResult) {
        guard let relay else {
            relayNotInitializedResult(result, operation: "cancelStream")
            return
        }
        guard let uuid = UUID(uuidString: streamId) else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid streamId", details: nil))
            return
        }
        guard let context = relaySseContextByStreamId[streamId] else {
            result(false)
            return
        }

        Task {
            do {
                try await relay.cancelServerSentEventStream(
                    relayServerUrlString: context.serverUrl,
                    streamId: uuid,
                    pathnamePrefix: context.pathnamePrefix
                )
                relaySseContextByStreamId.removeValue(forKey: streamId)
                emitEvent([
                    "type": "sseCancelled",
                    "streamId": streamId,
                    "timestamp": ISO8601DateFormatter().string(from: Date())
                ])
                result(true)
            } catch {
                result(FlutterError(code: "SSE_CANCEL_ERROR", message: error.localizedDescription, details: nil))
            }
        }
    }

    // MARK: RelayServerSentEventDelegate
    public func relayServerSentEventDidReceiveResponse(from relayServerUrl: String,
                                                       streamId: UUID,
                                                       response: URLResponse) {
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        let headers = (response as? HTTPURLResponse)?.allHeaderFields ?? [:]
        emitEvent([
            "type": "sseOpened",
            "streamId": streamId.uuidString,
            "statusCode": statusCode as Any,
            "headers": headers,
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ])
    }

    public func relayServerSentEventDidReceiveData(from relayServerUrl: String,
                                                   streamId: UUID,
                                                   data: Data) {
        // Forward the decrypted bytes untouched. The plugin is a binding, not a framework: it does
        // not parse text/event-stream, because URLSession would not have either. A caller that
        // streams events already owns a parser (MteRelay's RelaySseParser is available opt-in).
        emitSseDataEvent(streamId: streamId.uuidString, data: data)
    }

    public func relayServerSentEventDidComplete(from relayServerUrl: String,
                                                streamId: UUID,
                                                response: URLResponse?) {
        let sid = streamId.uuidString
        relaySseContextByStreamId.removeValue(forKey: sid)
        emitEvent([
            "type": "sseCompleted",
            "streamId": sid,
            "statusCode": (response as? HTTPURLResponse)?.statusCode as Any,
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ])
    }

    public func relayServerSentEventDidFail(from relayServerUrl: String,
                                            streamId: UUID,
                                            error: RelayClientError) {
        // Failed after opening, or refused: whatever data arrived is not the whole body.
        let sid = streamId.uuidString
        relaySseContextByStreamId.removeValue(forKey: sid)
        var event = relayErrorDetails(error)
        event["type"] = "sseError"
        event["streamId"] = sid
        event["message"] = error.localizedDescription
        event["timestamp"] = ISO8601DateFormatter().string(from: Date())
        emitEvent(event)
    }

    /// What Dart needs to rebuild a typed relay error: the relay's code, its registry reason
    /// when the library surfaced one, and the recovery outcome when one ran.
    private func relayErrorDetails(_ error: Error) -> [String: Any] {
        if let tls = Self.tlsErrorDetails(error) { return tls }
        switch error as? RelayClientError {
        case .pairReplaced(let code)?:
            return ["statusCode": code, "outcome": "pairReplaced"]
        case .pairReplaceFailed(let code)?:
            return ["statusCode": code, "outcome": "pairReplaceFailed"]
        case .fullRepairSuccess(let code)?:
            return ["statusCode": code, "outcome": "fullRepairSuccess"]
        case .fullRepairCatastrophic(let code)?:
            return ["statusCode": code, "outcome": "fullRepairFailed"]
        case .relayStatus(let code, let reason)?:
            var details: [String: Any] = ["statusCode": code]
            if let reason { details["reason"] = reason }
            return details
        case .relayRejectedRequest(let code)?:
            return ["statusCode": code]
        default:
            return ["statusCode": -1]
        }
    }

    /// The status and reason token Dart maps to a client certificate or trust exception.
    static func tlsErrorDetails(_ error: Error) -> [String: Any]? {
        switch error as? RelayClientError {
        case .clientCertificateRefused(let reason, _)?:
            return ["statusCode": reason == RelayClientError.handshakeRefused ? -1 : 484, "reason": reason]
        case .clientIdentityUnavailable?:
            return ["statusCode": -1, "reason": "client_identity_unavailable"]
        case .serverCertificateUntrusted?:
            return ["statusCode": -1, "reason": "server_certificate_untrusted"]
        default:
            return nil
        }
    }

    // MARK: Client certificates

    private static let orderError = "configureTls must run before the first request or initialize."

    /// Builds the relay once, with the stored TLS options; later calls reuse it, as on Android.
    private func initializeRelay(_ result: @escaping FlutterResult) {
        if relay != nil {
            result("Relay Initialized")
            return
        }
        pendingInitializeResults.append(result)
        guard pendingInitializeResults.count == 1 else { return }
        let options = tlsOptions
        Task {
            do {
                let httpClient = options.map { URLSessionRelayHTTPClient(tls: $0) } ?? URLSessionRelayHTTPClient()
                let built = try await Relay(httpClient: httpClient)
                DispatchQueue.main.async { self.finishInitialization(built, applied: options, nil) }
            } catch {
                DispatchQueue.main.async { self.finishInitialization(nil, applied: options, error) }
            }
        }
    }

    /// Applies an identity set while the relay was being built, then answers every waiting
    /// initialize. `applied` holds the options the relay has now; main thread only.
    private func finishInitialization(_ built: Relay?, applied: RelayTLSOptions?, _ error: Error?) {
        if let built, let wanted = tlsOptions, wanted.clientIdentity != applied?.clientIdentity {
            Task {
                do {
                    try await built.setClientIdentity(wanted.clientIdentity)
                    DispatchQueue.main.async { self.finishInitialization(built, applied: wanted, nil) }
                } catch {
                    DispatchQueue.main.async { self.finishInitialization(nil, applied: applied, error) }
                }
            }
            return
        }
        let results = pendingInitializeResults
        pendingInitializeResults.removeAll()
        if let built {
            built.relayServerSentEventDelegate = self
            relay = built
            results.forEach { $0("Relay Initialized") }
        } else {
            let failure = FlutterError(code: "INITIALIZE_RELAY_ERROR",
                                       message: error?.localizedDescription ?? "Relay initialization failed.",
                                       details: nil)
            results.forEach { $0(failure) }
        }
    }

    private func configureTls(_ arguments: Any?, _ result: @escaping FlutterResult) {
        let options: RelayTLSOptions
        do {
            guard let args = arguments as? [String: Any] else {
                throw TLSArgumentError("configureTls needs a map of arguments.")
            }
            options = RelayTLSOptions(clientIdentity: try Self.clientIdentity(from: args["identity"]),
                                      trustedCertificates: try Self.trustedCertificates(from: args["trustedCertificates"]))
        } catch {
            result(Self.configurationError(error.localizedDescription))
            return
        }
        guard let relay else {
            // A relay being built keeps the trust it started with; finishInitialization applies the identity.
            let trustMatches = tlsOptions.map { Self.sameTrust($0, options) } ?? false
            if !pendingInitializeResults.isEmpty, !trustMatches {
                result(Self.configurationError(
                    "\(Self.orderError) initialize is already running with other trusted certificates, or without TLS options."))
                return
            }
            tlsOptions = options
            result(nil)
            return
        }
        guard let current = tlsOptions, Self.sameTrust(current, options) else {
            result(Self.configurationError(
                "\(Self.orderError) The relay is already built with other trusted certificates, or without TLS options."))
            return
        }
        Task {
            do {
                try await relay.setClientIdentity(options.clientIdentity)
                DispatchQueue.main.async {
                    self.tlsOptions = options
                    result(nil)
                }
            } catch {
                DispatchQueue.main.async { result(Self.configurationError(error.localizedDescription)) }
            }
        }
    }

    private func setClientIdentity(_ arguments: Any?, _ result: @escaping FlutterResult) {
        let identity: RelayClientIdentity?
        do {
            identity = try Self.clientIdentity(from: (arguments as? [String: Any])?["identity"])
        } catch {
            result(Self.configurationError(error.localizedDescription))
            return
        }
        guard let relay else {
            guard tlsOptions != nil else {
                result(Self.configurationError("Call configureTls before setClientIdentity."))
                return
            }
            // A relay being built gets it in finishInitialization.
            tlsOptions?.clientIdentity = identity
            result(nil)
            return
        }
        Task {
            do {
                try await relay.setClientIdentity(identity)
                DispatchQueue.main.async {
                    self.tlsOptions?.clientIdentity = identity
                    result(nil)
                }
            } catch {
                DispatchQueue.main.async { result(Self.configurationError(error.localizedDescription)) }
            }
        }
    }

    static func clientIdentity(from value: Any?) throws -> RelayClientIdentity? {
        guard let value, !(value is NSNull) else { return nil }
        guard let map = value as? [String: Any] else {
            throw TLSArgumentError("identity must be a map.")
        }
        switch map["kind"] as? String {
        case "pkcs12":
            guard let data = map["data"] as? FlutterStandardTypedData,
                  let password = map["password"] as? String else {
                throw TLSArgumentError("A PKCS#12 identity needs its bytes and a password.")
            }
            return try RelayClientIdentity.pkcs12(data.data, password: password)
        case "keychain":
            guard let alias = map["alias"] as? String, !alias.isEmpty else {
                throw TLSArgumentError("A keychain identity needs a label.")
            }
            return RelayClientIdentity.keychain(label: alias)
        default:
            throw TLSArgumentError("Unknown identity kind: \(String(describing: map["kind"])).")
        }
    }

    static func trustedCertificates(from value: Any?) throws -> [SecCertificate]? {
        guard let value, !(value is NSNull) else { return nil }
        guard let items = value as? [Any] else {
            throw TLSArgumentError("trustedCertificates must be a list.")
        }
        var certificates: [SecCertificate] = []
        for (index, item) in items.enumerated() {
            guard let der = item as? FlutterStandardTypedData,
                  let certificate = SecCertificateCreateWithData(nil, der.data as CFData) else {
                throw TLSArgumentError("trustedCertificates[\(index)] is not a DER X.509 certificate.")
            }
            certificates.append(certificate)
        }
        return certificates
    }

    /// Trusted certificates compared as the native options compare them, identities aside.
    static func sameTrust(_ a: RelayTLSOptions, _ b: RelayTLSOptions) -> Bool {
        RelayTLSOptions(trustedCertificates: a.trustedCertificates) == RelayTLSOptions(trustedCertificates: b.trustedCertificates)
    }

    static func configurationError(_ message: String) -> FlutterError {
        FlutterError(code: "CONFIGURATION_ERROR", message: message, details: nil)
    }

    private func emitSseDataEvent(streamId: String, data: Data) {
        emitEvent([
            "type": "sseData",
            "streamId": streamId,
            "dataBase64": data.base64EncodedString(),
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ])
    }
    
    // MARK: Flutter Method Calls to Relay
    fileprivate func relayFileStreamUpload(_ args: [String: Any],
                                           _ relay: Relay,
                                           _ result: @escaping FlutterResult) {
        let pathnamePrefix = args["pathnamePrefix"] as? String
        guard let urlString = args["serverUrl"] as? String,
              let route = args["route"] as? String,
              let url = Self.requestURL(serverUrl: urlString, route: route),
              let method = args["method"] as? String,
              let headers = args["headers"] as? [String: String],
              let unencryptedHeaders = args["unencryptedHeaders"] as? [String] else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.allHTTPHeaderFields = headers

        // Answers with the operation id at once, as Android does, and reports the outcome on
        // relayStreamResponseStream and the events stream. It used to answer only when the
        // upload finished, with a status string, so the two platforms' futures meant
        // different things and neither gave the id cancelOperation takes.
        let operationId = UUID().uuidString
        startTransfer(operationId, isUpload: true) {
            do {
                let (data, response) = try await relay.uploadFileStream(request: request, unencryptedHeaders: unencryptedHeaders, pathnamePrefix: pathnamePrefix)
                self.relayStreamResponse(from: urlString, data: data, response: response, error: nil)
            } catch {
                self.relayStreamResponse(from: urlString, data: nil, response: nil, error: error)
            }
        }
        result(operationId)
    }

    /// Runs an upload or download under `operationId` until it ends or is cancelled.
    private func startTransfer(_ operationId: String,
                               isUpload: Bool,
                               _ work: @escaping () async -> Void) {
        transferLock.lock()
        if isUpload { activeUploadCount += 1 }
        transferTasks[operationId] = Task {
            await work()
            self.transferLock.lock()
            self.transferTasks.removeValue(forKey: operationId)
            if isUpload { self.activeUploadCount -= 1 }
            self.transferLock.unlock()
        }
        transferLock.unlock()
    }

    /// The URL for `route` on `serverUrl`, with `route` used exactly as given.
    ///
    /// Dart sends the path and query already percent-encoded. `appendingPathComponent`
    /// encoded them again -- `?` to `%3F`, `%` to `%25` -- and the library's old decoding of
    /// the path happened to undo it. The library now sends the path as written (spec 8.1),
    /// so the URL has to be the one the caller meant.
    static func requestURL(serverUrl: String, route: String) -> URL? {
        var base = serverUrl
        while base.hasSuffix("/") { base.removeLast() }
        let path = route.hasPrefix("/") ? route : "/" + route
        return URL(string: base + path)
    }
    
    fileprivate func relayFileStreamDownload(_ args: [String: Any],
                                             _ relay: Relay,
                                             _ result: @escaping FlutterResult) {
        let pathnamePrefix = args["pathnamePrefix"] as? String
        guard let urlString = args["serverUrl"] as? String,
              let route = args["route"] as? String,
              let url = Self.requestURL(serverUrl: urlString, route: route),
              let method = args["method"] as? String,
              let headers = args["headers"] as? [String: String],
              let unencryptedHeaders = args["unencryptedHeaders"] as? [String],
              let destinationPath = args["destinationPath"] as? String else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.allHTTPHeaderFields = headers

        let downloadUrl = URL(fileURLWithPath: destinationPath)
        do {
            let parentDir = downloadUrl.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            result(FlutterError(code: "DOWNLOAD_STREAM_ERROR", message: "Unable to prepare download directory: \(error.localizedDescription)", details: nil))
            return
        }

        // The operation id at once, as for uploads and as on Android; the outcome arrives on
        // relayStreamResponseStream and the events stream.
        let operationId = UUID().uuidString
        startTransfer(operationId, isUpload: false) {
            do {
                let response = try await relay.downloadFile(with: request, to: downloadUrl, unencryptedHeaders: unencryptedHeaders, pathnamePrefix: pathnamePrefix)
                self.relayStreamResponse(from: urlString, data: nil, response: response, error: nil)
            } catch {
                self.relayStreamResponse(from: urlString, data: nil, response: nil, error: error)
            }
        }
        result(operationId)
    }
    
    fileprivate func rePair(_ args: [String: Any],
                            _ relay: Relay,
                            _ result: @escaping FlutterResult) {
        let pathnamePrefix = args["pathnamePrefix"] as? String
        guard let urlString = args["serverUrl"] as? String,
              let _ = URL(string: urlString) else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
        }

        Task {
            do {
                try await relay.rePairwithRelayServer(relayServerUrlString: urlString, pathnamePrefix: pathnamePrefix)
                let prefixSummary = pathnamePrefix ?? "<none>"
                let message = "Re-pair completed for server=\(urlString), pathnamePrefix=\(prefixSummary)"
                relayResponse(success: true, responseStr: message, errorMessage: nil)
                result(message)
            } catch {
                result(FlutterError(code: "REPAIR_ERROR", message: error.localizedDescription,
                                    details: relayErrorDetails(error)))
            }
        }
    }
    
    
    fileprivate func adjustRelaySettings(_ args: [String: Any],
                                         _ relay: Relay,
                                         _ result: @escaping FlutterResult) {
        let pathnamePrefix = args["pathnamePrefix"] as? String
        guard let urlString = args["serverUrl"] as? String,
              let _ = URL(string: urlString),
              let newPairPoolSize = args["pairPoolSize"] as? Int else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
        }

        let minPairs = args["minPairs"] as? Int ?? RelayHostSettings.defaultMinPairs
        let maxPairs = args["maxPairs"] as? Int ?? max(newPairPoolSize, minPairs)
        let keepAliveInterval =
            (args["keepAliveIntervalSeconds"] as? NSNumber)?.doubleValue ?? RelayHostSettings.defaultKeepAliveInterval
        let acquisitionWaitTime =
            (args["acquisitionWaitTime"] as? NSNumber)?.doubleValue ?? RelayHostSettings.defaultAcquisitionWaitTime

        // No chunk size: Relay 5.3.0 removed it -- the relay's advertised frame size
        // bounds every chunk.
        let settings = RelayHostSettings(
            minPairs: minPairs,
            basePairs: newPairPoolSize,
            maxPairs: maxPairs,
            keepAliveInterval: keepAliveInterval,
            acquisitionWaitTime: acquisitionWaitTime
        )

        // Acknowledge immediately to avoid UI stalls if native adjust call blocks.
        let prefixSummary = pathnamePrefix ?? "<none>"
        result("Relay settings update requested: server=\(urlString), pathnamePrefix=\(prefixSummary)")

        Task.detached { [weak self] in
            do {
                try await relay.adjustRelaySettings(
                    serverUrl: urlString,
                    pathnamePrefix: pathnamePrefix,
                    settings: settings
                )
                let message = "Relay settings updated: server=\(urlString), pathnamePrefix=\(prefixSummary), basePairs=\(newPairPoolSize), minPairs=\(minPairs), maxPairs=\(maxPairs)"
                self?.relayResponse(success: true, responseStr: message, errorMessage: nil)
            } catch {
                self?.relayResponse(
                    success: false,
                    responseStr: "\nAdjust RelaySettings Failed",
                    errorMessage: "Error: \(error.localizedDescription)"
                )
            }
        }
    }
    
    func writeToStream(arguments: [String: Any],
                       _ result: @escaping FlutterResult) {
        guard
            let streamID = arguments["streamID"] as? String,
            let data = arguments["data"] as? FlutterStandardTypedData,
            let outputStream = outputStreams[streamID]
        else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "writeToStream received invalid arguments.", details: nil))
            return
        }

        let bytes = [UInt8](data.data)
        writeToOutputStream(outputStream: outputStream, buffer: Data(bytes), result)
    }
    
    func closeStream(arguments: [String: Any],
                     _ result: @escaping FlutterResult) {
        guard
            let streamID = arguments["streamID"] as? String
        else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "closeStream received invalid arguments.", details: nil))
            return
        }

        if let stream = outputStreams[streamID] {
            stream.close()
            outputStreams.removeValue(forKey: streamID)
        }

        result("Stream closed")
    }
    
    func writeToOutputStream(outputStream: OutputStream,
                             buffer: Data,
                             _ result: @escaping FlutterResult) {
        var bytesLeft = buffer.count
        var totalBytesWritten = 0
        
        // Wait until the stream has space available and write in chunks
        while bytesLeft > 0 {
            if outputStream.hasSpaceAvailable {
                // Calculate the range of data to write
                let range = totalBytesWritten..<totalBytesWritten + bytesLeft
                let chunk = buffer.subdata(in: range)
                
                // Write data to the output stream
                let bytesWritten = chunk.withUnsafeBytes {
                    outputStream.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: bytesLeft)
                }
                
                // Check for errors
                if bytesWritten < 0 {
                    if let streamError = outputStream.streamError {
                        result(FlutterError(code: "STREAM_WRITE_ERROR", message: "Stream error: \(streamError.localizedDescription)", details: nil))
                    } else {
                        result(FlutterError(code: "STREAM_WRITE_ERROR", message: "Unknown stream write error.", details: nil))
                    }
                    return
                }
                
                // Update counters
                totalBytesWritten += bytesWritten
                bytesLeft -= bytesWritten
            } else {
                // Allow other events to process if the stream is not ready
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
            }
        }

        result("Chunk written")
    }
    
    fileprivate func enableFileLogging(_ args: Any?,
                                       _ result: @escaping FlutterResult) {
        var isEnabled: Bool?
        if let direct = args as? Bool {
            isEnabled = direct
        } else if let map = args as? [String: Any] {
            isEnabled = map["isEnabled"] as? Bool
        }

        guard let isEnabled else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
        }

        Task {
            do {
                try await Relay.enableFileLogging(isEnabled)
                let message = "Success! - File logging \(isEnabled ? "enabled" : "disabled")"
                result(message)
            } catch {
                result(FlutterError(code: "ENABLE_LOGGING_ERROR", message: error.localizedDescription, details: nil))
            }
        }
    }
    
    fileprivate func readLogFile(_ result: @escaping FlutterResult) {
        Task {
            do {
                result(try await Relay.readLogFile())
            } catch {
                result(FlutterError(code: "READ_LOG_ERROR", message: error.localizedDescription, details: nil))
            }
        }
    }
    
    fileprivate func clearLogFile(_ result: @escaping FlutterResult) {
        Task {
            do {
                try await Relay.clearLogFile()
                result("Log File Cleared")
            } catch {
                result(FlutterError(code: "CLEAR_LOG_ERROR", message: error.localizedDescription, details: nil))
            }
        }
    }
    
    func isUtf8Text(_ data: Data) -> Bool {
        if let _ = String(data: data, encoding: .utf8) {
            return true
        }
        return false
    }
}

/// A configureTls or setClientIdentity argument the plugin cannot use.
struct TLSArgumentError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Incremental SSE (`text/event-stream`) parser. Accepts raw stream bytes in
/// arbitrary chunks and returns one string per completed event — the joined
/// value(s) of that event's `data:` field(s). This lets the plugin emit one
/// parsed `data` value per `sseData` event, matching the Android plugin.
///
