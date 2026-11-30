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

package com.eclypses.mte_relay;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;


import androidx.annotation.NonNull;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

import com.eclypses.relay.LogHelper;
import com.eclypses.relay.Relay;
import com.eclypses.relay.RelayClientCertificateException;
import com.eclypses.relay.RelayClientIdentity;
import com.eclypses.relay.RelayClientIdentityUnavailableException;
import com.eclypses.relay.RelayClientSettings;
import com.eclypses.relay.RelayException;
import com.eclypses.relay.RelayServerCertificateUntrustedException;
import com.eclypses.relay.RelayTlsOptions;
import com.eclypses.relay.RelaySseListener;
import com.eclypses.relay.RelayFileRequestProperties;
import com.eclypses.relay.RelayResponseListener;
import com.eclypses.relay.RelayStreamCallback;
import com.eclypses.relay.RelayStreamCompletionCallback;
import com.eclypses.relay.RelayStreamResponseListener;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.io.PipedOutputStream;
import java.net.URL;
import okhttp3.Request.Builder;
import java.nio.charset.StandardCharsets;
import java.security.cert.CertificateException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

public class MteRelayClientPlugin implements FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler {
  private static final String TAG = "MteRelaySettings";
  private Context context;
  private MethodChannel methodChannel;
  private MethodChannel methodsChannel;
  private EventChannel eventsChannel;
  private EventChannel.EventSink eventSink;
  private Relay relay;
  // What configureTls stored, with the identity setClientIdentity last applied; null without TLS.
  private RelayTlsOptions tlsOptions;
  private final Map<String, OutputStream> outputStreams = new HashMap<>();
  private final Map<String, CountDownLatch> streamCompletionLatches = new ConcurrentHashMap<>();

  @Override
  public void onAttachedToEngine(@NonNull FlutterPluginBinding flutterPluginBinding) {
    this.context = flutterPluginBinding.getApplicationContext();
    methodChannel = new MethodChannel(flutterPluginBinding.getBinaryMessenger(), "mte_relay_client_plugin");
    methodsChannel = new MethodChannel(flutterPluginBinding.getBinaryMessenger(), "mte_relay/methods");
    eventsChannel = new EventChannel(flutterPluginBinding.getBinaryMessenger(), "mte_relay/events");
    methodChannel.setMethodCallHandler(this);
    methodsChannel.setMethodCallHandler(this);
    eventsChannel.setStreamHandler(this);
  }

  @Override
  public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
    this.context = null;
    if (methodChannel != null) {
      methodChannel.setMethodCallHandler(null);
      methodChannel = null;
    }
    if (methodsChannel != null) {
      methodsChannel.setMethodCallHandler(null);
      methodsChannel = null;
    }
    if (eventsChannel != null) {
      eventsChannel.setStreamHandler(null);
      eventsChannel = null;
    }
    eventSink = null;
  }

  @Override
  public void onListen(Object arguments, EventChannel.EventSink events) {
    this.eventSink = events;
  }

  @Override
  public void onCancel(Object arguments) {
    this.eventSink = null;
  }

  // RELAY CALLBACKS
  RelayResponseListener relayResponseListener = (success, message) -> relayResponse(success, message, null);

  private void relayResponse(boolean success, String responseStr, String errorMessage) {
    String safeResponse = responseStr != null ? responseStr : "";
    String resultMessage = "Relay Response: " + success + " " + safeResponse + " "
        + (errorMessage != null ? errorMessage : "");

    postToMain(() -> {
      if (methodChannel != null) {
        methodChannel.invokeMethod("relayResponseMessage", resultMessage);
      }
    });

    emitEvent(new HashMap<String, Object>() {{
      put("type", success ? "completed" : "failed");
      put("message", resultMessage);
      put("timestamp", java.time.Instant.now().toString());
    }});
  }

  private void relayStreamResponseMethod(
      int statusCode,
      boolean success,
      String responseStr,
      String errorMessage,
      Map<String, List<String>> responseHeaders) {
    relayStreamResponseMethod(statusCode, success, responseStr, errorMessage, responseHeaders,
        success ? null : clientCertificateReason(statusCode, responseHeaders));
  }

  private void relayStreamResponseMethod(
      int statusCode,
      boolean success,
      String responseStr,
      String errorMessage,
      Map<String, List<String>> responseHeaders,
      String reason) {

    Map<String, Object> args = new HashMap<>();
    byte[] responseData = responseStr != null
        ? responseStr.getBytes(StandardCharsets.UTF_8)
        : new byte[0];
    args.put("success", success);
    args.put("data", responseData);
    args.put("headers", responseHeaders);
    args.put("relayError", errorMessage);
    args.put("pluginError", null);
    args.put("statusCode", statusCode);
    args.put("reason", reason);

    postToMain(() -> {
      if (methodChannel != null) {
        methodChannel.invokeMethod("relayStreamResponse", args);
      }
    });

    emitEvent(new HashMap<String, Object>() {{
      put("type", success ? "response" : "failed");
      put("statusCode", statusCode);
      put("headers", responseHeaders != null ? responseHeaders : new HashMap<String, List<String>>());
      put("message", errorMessage);
      put("reason", reason);
      put("timestamp", java.time.Instant.now().toString());
    }});
  }

  RelayStreamResponseListener listener = new RelayStreamResponseListener() {
    @Override
    public void relayStreamResponse(int statusCode, boolean success, String responseStr,
                                    String errorMessage, Map<String, List<String>> responseHeaders) {
      relayStreamResponseMethod(statusCode, success, responseStr, errorMessage, responseHeaders);
    }

    @Override
    public void onFailure(Throwable cause) {
      relayStreamResponseMethod(tlsStatus(cause), false, null, cause.getMessage(), null, tlsReason(cause));
    }
  };

  RelayStreamCallback relayStreamCallback = new RelayStreamCallback() {
    @Override
    public void getRequestBodyStream(PipedOutputStream outputStream) {
      String streamID = UUID.randomUUID().toString();
      CountDownLatch completionLatch = new CountDownLatch(1);
      outputStreams.put(streamID, outputStream);
      streamCompletionLatches.put(streamID, completionLatch);

      // Run the invokeMethod call on the main thread
      postToMain(() -> {
        if (methodChannel != null) {
          methodChannel.invokeMethod("getFileStream", streamID);
        }
      });

      try {
        boolean completed = completionLatch.await(5, TimeUnit.MINUTES);
        if (!completed) {
          relayStreamResponseMethod(
              -1,
              false,
              null,
              "Timed out waiting for streamed upload chunks from Flutter.",
              null);
        }
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        relayStreamResponseMethod(
            -1,
            false,
            null,
            "Interrupted while waiting for streamed upload chunks: " + e.getMessage(),
            null);
      } finally {
        streamCompletionLatches.remove(streamID);
      }
    }
  };

  RelayStreamCompletionCallback relayStreamCompletionCallback = new RelayStreamCompletionCallback() {
    @Override
    public void onProgressUpdate(int bytesCompleted, int totalBytes) {
      double streamCompletionPercentage = ((double) bytesCompleted / totalBytes);

      postToMain(() -> {
        if (methodChannel != null) {
          methodChannel.invokeMethod("streamCompletionPercentage", streamCompletionPercentage);
        }
      });

      emitEvent(new HashMap<String, Object>() {{
        put("type", "uploadProgress");
        put("bytesCompleted", bytesCompleted);
        put("totalBytes", totalBytes);
        put("timestamp", java.time.Instant.now().toString());
      }});
    }
  };

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
    switch (call.method) {

      case "getPlatformVersion":
        result.success("Android " + android.os.Build.VERSION.RELEASE);
        break;

      case "initializeRelay":
      case "initialize":
        initializeRelay(result);
        break;

      case "configureTls":
        configureTls(call.arguments, result);
        break;

      case "setClientIdentity":
        setClientIdentity(call.arguments, result);
        break;

      case "startUpload":
        if (!ensureRelayInitialized(result, "startUpload")) {
          break;
        }
        relayFileStreamUpload(ensureArgumentsMap(call.arguments), result);
        break;

      case "startDownload":
        if (!ensureRelayInitialized(result, "startDownload")) {
          break;
        }
        relayFileStreamDownload(ensureArgumentsMap(call.arguments), result);
        break;

      case "cancelOperation":
        if (!ensureRelayInitialized(result, "cancelOperation")) {
          break;
        }
        cancelOperation(ensureArgumentsMap(call.arguments), result);
        break;

      case "startStream":
        if (!ensureRelayInitialized(result, "startStream")) {
          break;
        }
        startStream(ensureArgumentsMap(call.arguments), result);
        break;

      case "cancelStream":
        if (!ensureRelayInitialized(result, "cancelStream")) {
          break;
        }
        cancelStream(ensureArgumentsMap(call.arguments), result);
        break;

      case "repair":
        if (!ensureRelayInitialized(result, "repair")) {
          break;
        }
        try {
          rePair(ensureArgumentsMap(call.arguments), result);
        } catch (IllegalArgumentException e) {
          result.error("INVALID_ARGUMENTS", e.getMessage(), null);
        }
        break;

      case "updateSettings":
        if (!ensureRelayInitialized(result, "updateSettings")) {
          break;
        }
        try {
          Map<String, Object> adjustRelayArgs = ensureArgumentsMap(call.arguments);
          // Don't dump the whole args map — log specific fields only (§0).
          LogHelper.debug(TAG, () -> "updateSettings request received");
          final Map<String, Object> asyncAdjustRelayArgs = new HashMap<>(adjustRelayArgs);
          new Thread(() -> adjustRelaySettings(asyncAdjustRelayArgs), "relay-adjust-settings").start();
          LogHelper.debug(TAG, () -> "updateSettings acknowledged to Flutter");
          result.success("Relay settings update requested");
        } catch (IllegalArgumentException e) {
          result.error("INVALID_ARGUMENTS", e.getMessage(), null);
        }
        break;

      case "getSettings":
        if (!ensureRelayInitialized(result, "getSettings")) {
          break;
        }
        getSettings(ensureArgumentsMap(call.arguments), result);
        break;

      case "getKeepAliveDiagnostics":
        if (!ensureRelayInitialized(result, "getKeepAliveDiagnostics")) {
          break;
        }
        getKeepAliveDiagnostics(ensureArgumentsMap(call.arguments), result);
        break;

      case "writeToStream":
        try {
          Map<String, Object> writeToStreamArgs = ensureArgumentsMap(call.arguments);
          writeToStream(writeToStreamArgs, result);
        } catch (IllegalArgumentException e) {
          result.error("INVALID_ARGUMENTS", e.getMessage(), null);
        }
        break;

      case "closeStream":
        try {
          Map<String, Object> closeStreamArgs = ensureArgumentsMap(call.arguments);
          closeStream(closeStreamArgs, result);
        } catch (IllegalArgumentException e) {
          result.error("INVALID_ARGUMENTS", e.getMessage(), null);
        }
        break;

      case "enableFileLogging":
        enableFileLogging(call.arguments, result);
        break;

      case "readLogFile":
        readLogFile(result);
        break;

      case "clearLogFile":
        clearLogFile(result);
        break;

      default:
        result.notImplemented();
        break;
    }
  }

  // Every reply to Dart goes through here; a unit test runs the task in place.
  void postToMain(Runnable task) {
    new Handler(Looper.getMainLooper()).post(task);
  }

  private void emitEvent(Map<String, Object> event) {
    postToMain(() -> {
      if (eventSink != null) {
        eventSink.success(event);
      }
    });
  }

  // CALL TO NATIVE METHODS

  @SuppressWarnings("unchecked")
  private void relayFileStreamUpload(Map<String, Object> args, MethodChannel.Result result) {
    String[] unencryptedHeaders = new String[0];
    try {
      String fullUrlString = getFullUrlString(args);
      String pathnamePrefix = (String) args.get("pathnamePrefix");
      String methodString = (String) args.get("method");
      Map<String, String> headers = (Map<String, String>) args.get("headers");
      List<String> unencryptedHeadersList = (List<String>) args.get("unencryptedHeaders");
      if (unencryptedHeadersList != null) {
        unencryptedHeaders = unencryptedHeadersList.toArray(new String[0]);
      }

      if (fullUrlString == null || methodString == null || headers == null) {
        result.error("INVALID_ARGUMENTS", "Invalid arguments", null);
        return;
      }
      if (!methodString.equals("POST")) {
        result.error(
            "INVALID_ARGUMENTS",
            "Only POST requests are supported for streamed file uploads.",
            null);
        return;
      }

      URL url = new URL(fullUrlString);
      String protocol = url.getProtocol();
      String authority = url.getAuthority();
      // getFile() is the path and the query, both as written; getPath() dropped the query,
      // so an upload or download to a route with parameters reached the origin without them.
      String route = url.getFile();
      String host = protocol + "://" + authority;

      RelayFileRequestProperties reqProperties = new RelayFileRequestProperties(
          host,
          route,
          pathnamePrefix,
          headers,
          unencryptedHeaders,
          relayStreamCallback);

      // The operation id, which is what the Dart API documents and what cancelOperation
      // takes. A status string here left no way to cancel one upload.
      String operationId = relay.startUploadFile(
          reqProperties,
          listener,
          (i, i1) -> relayStreamCompletionCallback.onProgressUpdate(i, i1));

      result.success(operationId);

    } catch (Exception e) {
      result.error("", e.getMessage(), null);
    }
  }

  @SuppressWarnings("unchecked")
  private void relayFileStreamDownload(Map<String, Object> args, MethodChannel.Result result) {
    String[] unencryptedHeaders = new String[0];
    try {
      String fullUrlString = getFullUrlString(args);
      String pathnamePrefix = (String) args.get("pathnamePrefix");
      String methodString = (String) args.get("method");
      Map<String, String> headers = (Map<String, String>) args.get("headers");
      List<String> unencryptedHeadersList = (List<String>) args.get("unencryptedHeaders");
      if (unencryptedHeadersList != null) {
        unencryptedHeaders = unencryptedHeadersList.toArray(new String[0]);
      }
      String destinationPath = (String) args.get("destinationPath");

      if (fullUrlString == null || methodString == null || headers == null || destinationPath == null) {
        result.error("INVALID_ARGUMENTS", "Invalid arguments", null);
        return;
      }
      if (destinationPath.trim().isEmpty()) {
        result.error("INVALID_ARGUMENTS", "'destinationPath' must not be blank.", null);
        return;
      }
      if (!methodString.equals("GET")) {
        result.error(
            "INVALID_ARGUMENTS",
            "Only GET requests are supported for streamed file downloads.",
            null);
        return;
      }

      URL url = new URL(fullUrlString);
      String protocol = url.getProtocol();
      String authority = url.getAuthority();
      // getFile() is the path and the query, both as written; getPath() dropped the query,
      // so an upload or download to a route with parameters reached the origin without them.
      String route = url.getFile();
      String host = protocol + "://" + authority;

      // The download overload takes (serverPath, route, downloadPath, pathnamePrefix, ...).
      // These two were swapped, so the device file path became the pathname prefix and was
      // put in front of the route: the relay matched nothing and every download was a 404.
      RelayFileRequestProperties reqProperties = new RelayFileRequestProperties(
          host,
          route,
          destinationPath,
          pathnamePrefix,
          headers,
          unencryptedHeaders);

        String operationId = relay.startDownloadFile(
          reqProperties,
          listener);

      result.success(operationId);

    } catch (Exception e) {
      result.error("", e.getMessage(), null);
    }
  }

  @SuppressWarnings("unchecked")
  void flattenResponseHeaderMap(Map<String, List<String>> headerMap,
                                Map<String, String> flatHeaders) {
    if (headerMap == null) return;
    for (Map.Entry<String, List<String>> entry : headerMap.entrySet()) {
      if (entry.getValue() != null) {
        flatHeaders.put(entry.getKey(), String.join(",", entry.getValue()));
      }
    }
  }

  private String getFullUrlString(Map<String, Object> args) {
    String urlString = (String) args.get("serverUrl");
    String route = (String) args.get("route");

    if (!route.startsWith("/")) {
      route = "/" + route;
    }
    String fullUrlString = urlString + route;
    return fullUrlString;
  }

  private void writeToStream(Map<String, Object> args, MethodChannel.Result result) {
    String streamID = (String) args.get("streamID");
    byte[] data = (byte[]) args.get("data");
    OutputStream outputStream = outputStreams.get(streamID);

    if (streamID == null || data == null || outputStream == null) {
      result.error("INVALID_ARGUMENTS", "writeToStream received invalid arguments.", null);
      relayStreamResponseMethod(
          -1,
          false,
          "",
          "writeToStream received invalid arguments.",
          null);
      return;
    }
    if (!writeToOutputStream(outputStream, data)) {
      result.error("STREAM_WRITE_ERROR", "Failed to write chunk to output stream.", null);
      return;
    }

    result.success("Chunk written");
  }

  private void closeStream(Map<String, Object> args, MethodChannel.Result result) {

    String streamID = (String) args.get("streamID");
    if (streamID == null) {
      result.error("INVALID_ARGUMENTS", "closeStream received invalid arguments.", null);
      relayStreamResponseMethod(
          -1,
          false,
          "",
          "closeStream received invalid arguments.",
          null);
      return;
    }

    OutputStream outputStream = outputStreams.remove(streamID);
    if (outputStream != null) {
      try {
        outputStream.close(); // Ensure it is closed
      } catch (IOException e) {
        result.error("STREAM_CLOSE_ERROR", "closeStream Exception: " + e.getMessage(), null);
        relayStreamResponseMethod(
            -1,
            false,
            null,
            "closeStream Exception: " + e.getMessage(),
            null);
        return;
      }
    }

    CountDownLatch completionLatch = streamCompletionLatches.remove(streamID);
    if (completionLatch != null) {
      completionLatch.countDown();
    }

    result.success("Stream closed");
  }

  private void rePair(Map<String, Object> args, MethodChannel.Result result) {
    String urlString = (String) args.get("serverUrl");
    String pathnamePrefix = (String) args.get("pathnamePrefix");

    if (urlString == null || urlString.isEmpty()) {
      result.error("INVALID_ARGUMENTS", "'url' is required for rePair.", null);
      return;
    }

    // The library repairs on a background thread. Answer only once it has finished, as iOS does,
    // so a caller that awaits repair() sends its next request against the new pairs.
    try {
      relay.rePairWithRelayServer(urlString, pathnamePrefix, (success, message) -> {
        relayResponse(success, message, null);
        postToMain(() -> {
          if (success) {
            result.success(message);
          } else {
            result.error("REPAIR_ERROR", message, null);
          }
        });
      });
    } catch (Exception e) {
      result.error("REPAIR_ERROR", e.getMessage(), null);
    }
  }

  private void adjustRelaySettings(Map<String, Object> args) {
    String serverUrl = (String) args.get("serverUrl");
    String pathnamePrefix = (String) args.get("pathnamePrefix");
    LogHelper.debug(TAG, () -> "adjustRelaySettings start serverUrl=" + serverUrl
        + " pathnamePrefix=" + pathnamePrefix);

    try {
      if (serverUrl == null || serverUrl.isEmpty()) {
        throw new IllegalArgumentException("'url' is required for adjustRelaySettings.");
      }

      int basePairs = asInt(args.get("pairPoolSize"), 0);
      if (basePairs <= 0) {
        throw new IllegalArgumentException("'pairPoolSize' or settings.basePairs is required.");
      }

      int minPairs = asInt(args.get("minPairs"), Math.max(1, basePairs));
      int maxPairs = asInt(args.get("maxPairs"), Math.max(basePairs, minPairs));
      int keepAlive = asInt(args.get("keepAliveIntervalSeconds"), 300);
      double acquisitionWait = asDouble(args.get("acquisitionWaitTime"), 1.0);

      RelayClientSettings settings = new RelayClientSettings(
          minPairs,
          basePairs,
          maxPairs,
          keepAlive,
          acquisitionWait);

      String responseMessage = relay.adjustRelaySettings(
          serverUrl,
          pathnamePrefix,
          settings,
          relayResponseListener);
      LogHelper.debug(TAG, () -> "adjustRelaySettings completed response=" + responseMessage);
      relayResponse(
          true,
          responseMessage,
          null);
    } catch (Exception e) {
      LogHelper.error(TAG, "adjustRelaySettings failed", e);
      relayResponse(
          false,
          "\nAdjust RelaySettings Failed",
          "Error: " + e.getMessage());
    }
  }

  private void cancelOperation(Map<String, Object> args, MethodChannel.Result result) {
    String operationId = (String) args.get("operationId");
    if (operationId == null || operationId.isEmpty()) {
      result.error("INVALID_ARGUMENTS", "'operationId' is required.", null);
      return;
    }

    try {
      // Whether anything had that id, as iOS answers: true for an unknown id told the
      // caller something was stopped when nothing was.
      result.success(relay.cancelStreamingOperation(operationId));
    } catch (Exception e) {
      result.error("CANCEL_OPERATION_ERROR", e.getMessage(), null);
    }
  }

  private void getSettings(Map<String, Object> args, MethodChannel.Result result) {
    String serverUrl = (String) args.get("serverUrl");
    String pathnamePrefix = (String) args.get("pathnamePrefix");

    if (serverUrl == null || serverUrl.isEmpty()) {
      result.error("INVALID_ARGUMENTS", "'serverUrl' is required for getSettings.", null);
      return;
    }

    try {
      final String resolvedServerUrl = serverUrl;
      LogHelper.debug(TAG, () -> "getSettings request serverUrl=" + resolvedServerUrl
          + " pathnamePrefix=" + pathnamePrefix);
      RelayClientSettings settings = relay.getRelaySettings(serverUrl);
      Map<String, Object> mapped = new HashMap<>();
      mapped.put("minPairs", settings.getMinPairs());
      mapped.put("basePairs", settings.getBasePairs());
      mapped.put("maxPairs", settings.getMaxPairs());
      mapped.put("keepAliveIntervalSeconds", settings.getKeepAliveIntervalSeconds());
      mapped.put("acquisitionWaitTime", settings.getAcquisitionWaitTime());
      LogHelper.debug(TAG, () -> "getSettings returning " + mapped);
      result.success(mapped);
    } catch (Exception e) {
      LogHelper.error(TAG, "getSettings failed", e);
      result.error("GET_SETTINGS_ERROR", e.getMessage(), null);
    }
  }

  private void getKeepAliveDiagnostics(Map<String, Object> args, MethodChannel.Result result) {
    String serverUrl = (String) args.get("serverUrl");
    if (serverUrl == null || serverUrl.isEmpty()) {
      result.error("INVALID_ARGUMENTS", "'serverUrl' is required.", null);
      return;
    }

    try {
      Object value = relay.getClass()
          .getMethod("getKeepAliveDiagnostics", String.class)
          .invoke(relay, serverUrl);
      String diagnostics = value != null ? value.toString() : "";
      result.success(diagnostics);
    } catch (Throwable e) {
      result.error("KEEP_ALIVE_DIAGNOSTICS_ERROR", e.getMessage(), null);
    }
  }

  private void startStream(Map<String, Object> args, MethodChannel.Result result) {
    String serverUrl = (String) args.get("serverUrl");
    String route = (String) args.get("route");
    String pathnamePrefix = (String) args.get("pathnamePrefix");
    if (serverUrl == null || serverUrl.isEmpty() || route == null || route.isEmpty()) {
      result.error("INVALID_ARGUMENTS", "'serverUrl' and 'route' are required.", null);
      return;
    }

    @SuppressWarnings("unchecked")
    Map<String, String> headers = args.get("headers") instanceof Map
        ? (Map<String, String>) args.get("headers")
        : new HashMap<>();

    @SuppressWarnings("unchecked")
    List<String> unencryptedHeadersList = args.get("unencryptedHeaders") instanceof List
        ? (List<String>) args.get("unencryptedHeaders")
        : List.of();
    String[] unencryptedHeaders = unencryptedHeadersList.toArray(new String[0]);

    String fullUrl = serverUrl + (route.startsWith("/") ? route : "/" + route);

    // Honor the caller's method + optional body so a streaming request can POST (e.g. an AI
    // prompt). Dart sends the body as raw bytes under the single `body` key.
    String methodString = args.get("method") instanceof String && !((String) args.get("method")).isEmpty()
        ? (String) args.get("method")
        : "GET";
    byte[] bodyBytes = args.get("body") instanceof byte[] ? (byte[]) args.get("body") : null;
    if (bodyBytes != null && bodyBytes.length == 0) {
      bodyBytes = null;
    }

    Builder reqBuilder = new okhttp3.Request.Builder().url(fullUrl);
    if (bodyBytes != null) {
      String contentType = args.get("contentType") instanceof String
          ? (String) args.get("contentType")
          : "application/octet-stream";
      okhttp3.RequestBody requestBody =
          okhttp3.RequestBody.create(bodyBytes, okhttp3.MediaType.parse(contentType));
      reqBuilder.method(methodString, requestBody);
    } else {
      reqBuilder.method(methodString, null);
    }
    for (Map.Entry<String, String> header : headers.entrySet()) {
      reqBuilder.addHeader(header.getKey(), header.getValue());
    }

    String streamId = relay.startEventStream(
        reqBuilder.build(),
        unencryptedHeaders,
        pathnamePrefix,
        new RelaySseListener() {
          @Override
          public void onOpened(String streamId, int statusCode, Map<String, List<String>> responseHeaders) {
            emitEvent(new HashMap<String, Object>() {{
              put("type", "sseOpened");
              put("streamId", streamId);
              put("statusCode", statusCode);
              put("headers", responseHeaders != null ? responseHeaders : new HashMap<String, List<String>>());
              put("timestamp", java.time.Instant.now().toString());
            }});
          }

          @Override
          public void onData(String streamId, byte[] data) {
            emitEvent(new HashMap<String, Object>() {{
              put("type", "sseData");
              put("streamId", streamId);
              put("dataBase64", Base64.getEncoder().encodeToString(data));
              put("timestamp", java.time.Instant.now().toString());
            }});
          }

          @Override
          public void onCompleted(String streamId) {
            emitEvent(new HashMap<String, Object>() {{
              put("type", "sseCompleted");
              put("streamId", streamId);
              put("timestamp", java.time.Instant.now().toString());
            }});
          }

          @Override
          public void onCancelled(String streamId) {
            emitEvent(new HashMap<String, Object>() {{
              put("type", "sseCancelled");
              put("streamId", streamId);
              put("timestamp", java.time.Instant.now().toString());
            }});
          }

          @Override
          public void onError(String streamId,
                              int statusCode,
                              String errorMessage,
                              Map<String, List<String>> responseHeaders) {
            emitEvent(new HashMap<String, Object>() {{
              put("type", "sseError");
              put("streamId", streamId);
              put("statusCode", statusCode);
              put("headers", responseHeaders != null ? responseHeaders : new HashMap<String, List<String>>());
              put("message", errorMessage);
              put("timestamp", java.time.Instant.now().toString());
            }});
          }

          @Override
          public void onFailure(String streamId, Throwable cause) {
            emitEvent(sseFailureEvent(streamId, cause));
          }
        });

    result.success(streamId);
  }

  private void cancelStream(Map<String, Object> args, MethodChannel.Result result) {
    String streamId = (String) args.get("streamId");
    if (streamId == null || streamId.isEmpty()) {
      result.error("INVALID_ARGUMENTS", "'streamId' is required.", null);
      return;
    }

    try {
      boolean cancelled = relay.cancelEventStream(streamId);
      result.success(cancelled);
    } catch (Exception e) {
      result.error("CANCEL_SSE_ERROR", e.getMessage(), null);
    }
  }

  @SuppressWarnings("unchecked")
  private void enableFileLogging(Object args, MethodChannel.Result result) {
    Boolean isEnabled;

    if (args instanceof Boolean) {
      isEnabled = (Boolean) args;
    } else if (args instanceof Map) {
      isEnabled = (Boolean) ((Map<String, Object>) args).get("isEnabled");
    } else {
      isEnabled = null;
    }

    if (isEnabled == null) {
      result.error("INVALID_ARGUMENTS", "'isEnabled' boolean is required.", null);
      return;
    }

    try {
      Relay.enableFileLogging(isEnabled);
      String message = "Success! - File logging " + (isEnabled ? "enabled" : "disabled");
      result.success(message);
    } catch (Exception e) {
      result.error("ENABLE_LOGGING_ERROR", e.getMessage(), null);
    }
  }

  private void readLogFile(MethodChannel.Result result) {
    try {
        String logContents = Relay.readLogFile();
        result.success(logContents);
    } catch (Exception e) {
        result.error("READ_LOG_ERROR", e.getMessage(), null);
    }
  }

  private void clearLogFile(MethodChannel.Result result) {
    try {
      Relay.clearLogFile();
      result.success("Log File Cleared");
    } catch (Exception e) {
      result.error("CLEAR_LOG_ERROR", e.getMessage(), null);
    }
  }

  private void initializeRelay(MethodChannel.Result result) {
    if (relay != null) {
      result.success("Relay Initialized");
      return;
    }
    if (context == null) {
      result.error("INITIALIZE_RELAY_ERROR", "Plugin context is null.", null);
      return;
    }

    try {
      relay = tlsOptions != null
          ? Relay.getInstance(context, null, true, tlsOptions)
          : Relay.getInstance(context);
    } catch (IllegalStateException e) {
      // Only the TLS overload refuses an existing relay for its settings; any other is a failed build.
      if (tlsOptions != null) {
        result.error("CONFIGURATION_ERROR", ORDER_ERROR + " " + e.getMessage(), null);
      } else {
        result.error("INITIALIZE_RELAY_ERROR", buildThrowableMessage(e), null);
      }
      return;
    } catch (Throwable throwable) {
      result.error("INITIALIZE_RELAY_ERROR", buildThrowableMessage(throwable), null);
      return;
    }

    if (relay == null) {
      result.error("INITIALIZE_RELAY_ERROR", "Relay.getInstance returned null.", null);
      return;
    }

    result.success("Relay Initialized");
  }

  private static final String ORDER_ERROR = "configureTls must run before the first request or initialize.";

  private void configureTls(Object arguments, MethodChannel.Result result) {
    RelayTlsOptions options;
    try {
      Map<String, Object> args = ensureArgumentsMap(arguments);
      options = new RelayTlsOptions.Builder()
          .clientIdentity(parseIdentity(args.get("identity")))
          .trustedCertificates(parseTrustedCertificates(args.get("trustedCertificates")))
          .build();
    } catch (IllegalArgumentException e) {
      result.error("CONFIGURATION_ERROR", e.getMessage(), null);
      return;
    }
    if (relay != null) {
      if (context == null) {
        result.error("CONFIGURATION_ERROR", "Plugin context is null.", null);
        return;
      }
      try {
        // The library compares the trusted certificates and applies the identity when they match.
        Relay.getInstance(context, null, true, options);
      } catch (IllegalStateException e) {
        result.error("CONFIGURATION_ERROR", ORDER_ERROR + " " + e.getMessage(), null);
        return;
      }
    }
    tlsOptions = options;
    result.success(null);
  }

  private void setClientIdentity(Object arguments, MethodChannel.Result result) {
    RelayClientIdentity identity;
    try {
      identity = parseIdentity(ensureArgumentsMap(arguments).get("identity"));
    } catch (IllegalArgumentException e) {
      result.error("CONFIGURATION_ERROR", e.getMessage(), null);
      return;
    }
    if (relay != null) {
      try {
        relay.setClientIdentity(identity);
      } catch (IllegalStateException e) {
        result.error("CONFIGURATION_ERROR",
            "setClientIdentity needs configureTls before the first request or initialize. " + e.getMessage(), null);
        return;
      }
    } else if (tlsOptions == null) {
      result.error("CONFIGURATION_ERROR", "Call configureTls before setClientIdentity.", null);
      return;
    }
    if (tlsOptions != null) {
      tlsOptions = new RelayTlsOptions.Builder()
          .clientIdentity(identity)
          .trustedCertificates(tlsOptions.getTrustedCertificates())
          .build();
    }
    result.success(null);
  }

  private RelayClientIdentity parseIdentity(Object value) {
    if (value == null) {
      return null;
    }
    if (!(value instanceof Map)) {
      throw new IllegalArgumentException("identity must be a map.");
    }
    Map<?, ?> map = (Map<?, ?>) value;
    Object kind = map.get("kind");
    if ("pkcs12".equals(kind)) {
      Object data = map.get("data");
      Object password = map.get("password");
      if (!(data instanceof byte[]) || !(password instanceof String)) {
        throw new IllegalArgumentException("A PKCS#12 identity needs its bytes and a password.");
      }
      char[] chars = ((String) password).toCharArray();
      try {
        return RelayClientIdentity.pkcs12((byte[]) data, chars);
      } catch (RelayException e) {
        throw new IllegalArgumentException(e.getMessage(), e);
      } finally {
        Arrays.fill(chars, '\0');
      }
    }
    if ("keychain".equals(kind)) {
      Object alias = map.get("alias");
      if (!(alias instanceof String) || ((String) alias).isEmpty()) {
        throw new IllegalArgumentException("A keychain identity needs an alias.");
      }
      if (context == null) {
        throw new IllegalArgumentException("Plugin context is null.");
      }
      return RelayClientIdentity.keyChain(context, (String) alias);
    }
    throw new IllegalArgumentException("Unknown identity kind: " + kind);
  }

  private static List<X509Certificate> parseTrustedCertificates(Object value) {
    if (value == null) {
      return null;
    }
    if (!(value instanceof List)) {
      throw new IllegalArgumentException("trustedCertificates must be a list.");
    }
    List<?> items = (List<?>) value;
    List<X509Certificate> certificates = new ArrayList<>();
    CertificateFactory factory;
    try {
      factory = CertificateFactory.getInstance("X.509");
    } catch (CertificateException e) {
      throw new IllegalArgumentException("X.509 is not available: " + e.getMessage(), e);
    }
    for (int i = 0; i < items.size(); i++) {
      Object item = items.get(i);
      if (!(item instanceof byte[])) {
        throw new IllegalArgumentException("trustedCertificates[" + i + "] must be bytes.");
      }
      try {
        certificates.add((X509Certificate) factory.generateCertificate(new ByteArrayInputStream((byte[]) item)));
      } catch (CertificateException | ClassCastException e) {
        throw new IllegalArgumentException(
            "trustedCertificates[" + i + "] is not an X.509 certificate: " + e.getMessage(), e);
      }
    }
    return certificates;
  }

  // The reason token Dart maps to a typed exception, or null for any other failure.
  static String tlsReason(Throwable cause) {
    if (cause instanceof RelayClientCertificateException) {
      return ((RelayClientCertificateException) cause).getReason();
    }
    if (cause instanceof RelayClientIdentityUnavailableException) {
      return "client_identity_unavailable";
    }
    if (cause instanceof RelayServerCertificateUntrustedException) {
      return "server_certificate_untrusted";
    }
    return null;
  }

  // The sseError event for a failure with no HTTP reply, typed by tlsReason when it is a TLS kind.
  static Map<String, Object> sseFailureEvent(String streamId, Throwable cause) {
    Map<String, Object> event = new HashMap<>();
    event.put("type", "sseError");
    event.put("streamId", streamId);
    event.put("statusCode", tlsStatus(cause));
    event.put("headers", new HashMap<String, List<String>>());
    event.put("message", cause.getMessage());
    event.put("reason", tlsReason(cause));
    event.put("timestamp", java.time.Instant.now().toString());
    return event;
  }

  static int tlsStatus(Throwable cause) {
    return cause instanceof RelayClientCertificateException
        ? ((RelayClientCertificateException) cause).getStatusCode()
        : -1;
  }

  // The 484 client certificate reason in X-MTE-Relay-Error, so transfer events carry it as on iOS.
  static String clientCertificateReason(int statusCode, Map<String, List<String>> headers) {
    if (statusCode != 484 || headers == null) {
      return null;
    }
    for (Map.Entry<String, List<String>> entry : headers.entrySet()) {
      if (entry.getKey() == null || !entry.getKey().equalsIgnoreCase("X-MTE-Relay-Error")
          || entry.getValue() == null || entry.getValue().isEmpty()) {
        continue;
      }
      String[] parts = entry.getValue().get(0).trim().split(" ");
      if (parts.length >= 2 && parts[0].equals("484")
          && (parts[1].equals(RelayClientCertificateException.CLIENT_CERT_REQUIRED)
              || parts[1].equals(RelayClientCertificateException.CLIENT_CERT_FORBIDDEN)
              || parts[1].equals(RelayClientCertificateException.AUTHZ_REVOKED))) {
        return parts[1];
      }
    }
    return null;
  }

  private String buildThrowableMessage(Throwable throwable) {
    if (throwable == null) {
      return "Unknown error";
    }

    Throwable cause = throwable;
    while (cause.getCause() != null) {
      cause = cause.getCause();
    }

    String message = cause.getMessage();
    if (message == null || message.isEmpty()) {
      return cause.toString();
    }
    return message;
  }

  private boolean ensureRelayInitialized(MethodChannel.Result result, String operation) {
    if (relay != null) {
      return true;
    }

    result.error(
        "RELAY_NOT_INITIALIZED",
        "Relay is not initialized. Await MteRelayClient.initialize() before " + operation
            + ". RelayHttpClient does this on its first request.",
        null);
    return false;
  }

  // UTILITY METHODS

  private boolean writeToOutputStream(OutputStream outputStream, byte[] buffer) {
    int totalBytesWritten = 0;
    try {
      while (totalBytesWritten < buffer.length) {
        int bytesToWrite = buffer.length - totalBytesWritten;
        outputStream.write(buffer, totalBytesWritten, bytesToWrite);
        totalBytesWritten += bytesToWrite;
      }
      outputStream.flush();
      return true;
    } catch (IOException e) {
      relayStreamResponseMethod(
          0,
          false,
          null,
          e.getMessage(),
          null);
      return false;
    }
  }





  private int asInt(Object value, int fallback) {
    if (value instanceof Number) {
      return ((Number) value).intValue();
    }
    return fallback;
  }

  private double asDouble(Object value, double fallback) {
    if (value instanceof Number) {
      return ((Number) value).doubleValue();
    }
    return fallback;
  }

  private boolean asBoolean(Object value, boolean fallback) {
    if (value instanceof Boolean) {
      return (Boolean) value;
    }
    return fallback;
  }

  private int readIntReflectively(Class<?> cls, Object target, String fieldName, int fallback) {
    try {
      return (int) cls.getField(fieldName).get(target);
    } catch (Throwable ignored) {
      return fallback;
    }
  }

  private double readDoubleReflectively(
      Class<?> cls,
      Object target,
      String fieldName,
      double fallback) {
    try {
      Object value = cls.getField(fieldName).get(target);
      if (value instanceof Number) {
        return ((Number) value).doubleValue();
      }
      return fallback;
    } catch (Throwable ignored) {
      return fallback;
    }
  }

  private boolean readBooleanReflectively(
      Class<?> cls,
      Object target,
      String fieldName,
      boolean fallback) {
    try {
      Object value = cls.getField(fieldName).get(target);
      if (value instanceof Boolean) {
        return (Boolean) value;
      }
      return fallback;
    } catch (Throwable ignored) {
      return fallback;
    }
  }

  @SuppressWarnings("unchecked")
  private Map<String, Object> ensureArgumentsMap(Object arguments) {
    if (arguments instanceof Map) {
      try {
        return (Map<String, Object>) arguments; // Suppressed internally
      } catch (ClassCastException e) {
        throw new IllegalArgumentException("Invalid argument map structure", e);
      }
    } else {
      throw new IllegalArgumentException("Expected arguments of type Map<String, Object>");
    }
  }

  public Context getContext() {
    return context;
  }
}
