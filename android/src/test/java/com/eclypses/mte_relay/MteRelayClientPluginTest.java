package com.eclypses.mte_relay;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;

import com.eclypses.relay.RelayClientCertificateException;
import com.eclypses.relay.RelayClientIdentityUnavailableException;
import com.eclypses.relay.RelayServerCertificateUntrustedException;

import io.flutter.plugin.common.EventChannel;

import java.io.IOException;
import java.security.cert.CertificateException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;

import org.junit.Before;
import org.junit.Test;

// The mapping from the native relay's typed failures to the events Dart reads a reason from.
public class MteRelayClientPluginTest {

  private static final RelayClientCertificateException REFUSED = new RelayClientCertificateException(
      RelayClientCertificateException.HANDSHAKE_REFUSED, -1, null, "The server ended the handshake.", null);
  private static final RelayClientCertificateException REQUIRED = new RelayClientCertificateException(
      RelayClientCertificateException.CLIENT_CERT_REQUIRED, 484, "certificate required", "484 from the relay", null);
  private static final RelayClientIdentityUnavailableException UNAVAILABLE =
      new RelayClientIdentityUnavailableException("The client identity lab could not be loaded.", null);
  private static final RelayServerCertificateUntrustedException UNTRUSTED =
      new RelayServerCertificateUntrustedException("Untrusted relay certificate.", new CertificateException("no anchor"));

  private final List<Map<String, Object>> events = new ArrayList<>();
  private MteRelayClientPlugin plugin;

  @Before
  public void setUp() {
    plugin = new MteRelayClientPlugin() {
      @Override
      void postToMain(Runnable task) {
        task.run();
      }
    };
    plugin.onListen(null, new EventChannel.EventSink() {
      @SuppressWarnings("unchecked")
      @Override
      public void success(Object event) {
        events.add((Map<String, Object>) event);
      }

      @Override
      public void error(String code, String message, Object details) {
      }

      @Override
      public void endOfStream() {
      }
    });
  }

  @Test
  public void tlsReasonNamesEachTlsKindAndNothingElse() {
    assertEquals("handshake_refused", MteRelayClientPlugin.tlsReason(REFUSED));
    assertEquals("client_cert_required", MteRelayClientPlugin.tlsReason(REQUIRED));
    assertEquals("client_identity_unavailable", MteRelayClientPlugin.tlsReason(UNAVAILABLE));
    assertEquals("server_certificate_untrusted", MteRelayClientPlugin.tlsReason(UNTRUSTED));
    assertNull(MteRelayClientPlugin.tlsReason(new IOException("Socket closed")));
  }

  @Test
  public void tlsStatusIsTheRefusalsStatusOrMinusOne() {
    assertEquals(-1, MteRelayClientPlugin.tlsStatus(REFUSED));
    assertEquals(484, MteRelayClientPlugin.tlsStatus(REQUIRED));
    assertEquals(-1, MteRelayClientPlugin.tlsStatus(UNAVAILABLE));
    assertEquals(-1, MteRelayClientPlugin.tlsStatus(new IOException("Socket closed")));
  }

  @Test
  public void transferOnFailureSendsAFailedEventWithTheReason() {
    plugin.listener.onFailure(REFUSED);
    plugin.listener.onFailure(UNTRUSTED);
    plugin.listener.onFailure(new IOException("Socket closed"));

    assertEquals(3, events.size());
    assertFailed(events.get(0), -1, "handshake_refused", "The server ended the handshake.");
    assertFailed(events.get(1), -1, "server_certificate_untrusted", "Untrusted relay certificate.");
    assertFailed(events.get(2), -1, null, "Socket closed");
  }

  @Test
  public void sseFailureEventCarriesTheStreamStatusAndReason() {
    Map<String, Object> event = MteRelayClientPlugin.sseFailureEvent("stream-1", REQUIRED);

    assertEquals("sseError", event.get("type"));
    assertEquals("stream-1", event.get("streamId"));
    assertEquals(484, event.get("statusCode"));
    assertEquals("client_cert_required", event.get("reason"));
    assertEquals("484 from the relay", event.get("message"));
    assertEquals(Collections.emptyMap(), event.get("headers"));

    Map<String, Object> network = MteRelayClientPlugin.sseFailureEvent("stream-2", new IOException("reset"));
    assertEquals(-1, network.get("statusCode"));
    assertNull(network.get("reason"));
  }

  @Test
  public void clientCertificateReasonReadsOnlyThe484ServerReasons() {
    Map<String, List<String>> forbidden =
        Collections.singletonMap("x-mte-relay-error", Collections.singletonList("484 client_cert_forbidden"));
    assertEquals("client_cert_forbidden", MteRelayClientPlugin.clientCertificateReason(484, forbidden));

    Map<String, List<String>> other =
        Collections.singletonMap("X-MTE-Relay-Error", Collections.singletonList("484 some_other_reason"));
    assertNull(MteRelayClientPlugin.clientCertificateReason(484, other));
    assertNull(MteRelayClientPlugin.clientCertificateReason(481, forbidden));
    assertNull(MteRelayClientPlugin.clientCertificateReason(484, null));
  }

  private static void assertFailed(Map<String, Object> event, int status, String reason, String message) {
    assertEquals("failed", event.get("type"));
    assertEquals(status, event.get("statusCode"));
    assertEquals(reason, event.get("reason"));
    assertEquals(message, event.get("message"));
  }
}
