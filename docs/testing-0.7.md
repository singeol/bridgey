# Bridgey 0.7 device checks

Use **0.7.0 (55)** on Android and Mac.
Keep existing app data to check saved pairings and preferences.
Record the commit, OS versions, device models, route and outcome. Automated
checks do not count as physical device checks.

## Automated Android and Mac checks

Run `./ci/test-interop.sh` from the repository root on a Mac with the Swift
toolchain, JDK 17+ and Android SDK 36. Use `--offline` if Gradle has already
cached the dependencies. The macOS job in Build runs the same command on
pushes and pull requests before packaging. The log shows each scenario by name.

The JVM runs Android's session code and launches a headless Swift peer.
Both use temporary ports on 127.0.0.1 and synthetic data. The tests never
start the installed app, access the system clipboard or read saved pairings.

| Test | What a passing result establishes |
| --- | --- |
| Mac reconnect | After a real TCP close, a simulated fresh discovery result lets the Mac open another socket and exchange data in a new session. |
| Android reconnect | With no new phone advertisement on Mac, the phone uses its delayed reverse connection to the interrupted peer. |
| QR | ZXing decodes the rendered Mac QR pixels. Both Android parsers agree. The Mac accepts the token before expiry and rejects expiry, a changed network and reuse. |
| QR during reconnect | The Mac closes a background connection without a QR token, then accepts the original code over a new connection on the same listener. |
| Relay | Android reads a generated Mac profile. The two session implementations exchange encrypted relay frames over loopback. |
| Extended relay | Android grants access and checks the Mac acknowledgement. The peers exchange synthetic battery, media, links, notification, call and Find Device messages, plus a file in both directions. The JVM compares all bytes and verifies that revocation blocks additional messages. |
| Bluetooth files | A fragmented loopback stream carries an encrypted test file to a temporary Mac folder and back. The two sides check acknowledgements, sequence and SHA-256. Android compares every returned byte. |
| Bluetooth actions | A simulated peer changes from the build 51 feature set to all nine features and back. It also grants and revokes live call status independently. The clients exchange Find Device commands, links in both directions, a synthetic notification and reply, and a call request with a matching confirmation response. No OS actions run. |
| Capabilities | Android recognizes the Mac Bluetooth service UUID. Both clients agree on supported features and message kinds for Bluetooth and Relay. |

The socket tests exchange ephemeral keys, Ping and heartbeat acknowledgments,
and formatted clipboard data with Unicode. Direct connections also check a
24 KiB binary chunk and its acknowledgment. The harness supplies discovery
results and drives the protocol below the UI and trust coordinators. Keep
device checks for permissions, first pairing, real Wi-Fi loss, background
behavior, camera links, Bluetooth radio, Android MediaStore and a live TLS relay.

## Privacy and updates

- Start on a test network with no previous pairing. Verify that only neutral device
  labels appear before approval. Compare codes, cancel once and then pair.
  Check the real names on both devices after approval. Reopen after 15 minutes
  and check that trusted discovery still works after the announcement rotates.
- Forget the peer on both devices and verify the generic labels return. Do not
  use a personal file, notification or clipboard for this test.
- Open Settings offline. No update request should be sent until the button is
  pressed. Check offline error and retry. A newer preview should never offer an
  older stable release. Verify the Play path separately using a Play install and
  the test account. The same package installed by ADB is a direct install.
- Test clipboard, QR and Ping on LAN, then Bluetooth without Wi-Fi, then LAN
  recovery. For Relay use a test server approved on both devices and confirm
  LAN recovery after returning to Wi-Fi. Never send real credentials to a tester.

## Install without losing an existing pairing

1. Use the signed **Verify Android Release** artifact for Android and the
   **Build** artifact for Mac from the same build 55 commit on `release/0.7`.
   Run `shasum -a 256 -c SHA256SUMS-macOS.txt` and
   `shasum -a 256 -c SHA256SUMS-Android.txt` in the matching folders.
2. Check the APK package `dev.bridgey.android`, build 55, and signing
   certificate SHA-256 against the [release verifier](../.github/workflows/verify-android-release.yml).
   Install the signed APK as an update. If Android rejects it, stop and check
   the signature and installed build number. Keep the existing installation
   and its data.
3. Quit Bridgey on Mac and replace it with the candidate.
   Mac test packages use ad hoc signing. Check that the existing pairing,
   device names and feature switches survive on both sides.

## First pass on a Samsung and Mac

| Check | Expected result |
| --- | --- |
| Disconnect a paired phone from the Mac menu. Immediately choose **Show QR code**, leave it open for 10 seconds, then scan. | The automatic retry does not show **Couldn’t connect** or consume the code. The same code works without **Dismiss**. Verify LAN and Ping. |
| Fresh pair using nearby discovery, once from each platform | Tap the desired device. Compare the code on both screens. Only the receiving device asks for confirmation. Check Ping and reconnect without another prompt. |
| Cancel on either side or leave the request unanswered for 90 seconds | Neither device saves trust. A later selection requires a new comparison. |
| Scan a fresh Mac QR with the Samsung camera | Tap the link, then approve in Bridgey. If a browser opens, tap **Open Bridgey**. No connection should start from the link alone. Try cancelling and opening a link while already connected. |
| Built-in scanner on a phone held upright | Preview and controls appear upright. Scan a new code, then repeat with a legacy Mac code. First pairing by QR still requires confirmation on both sides. |
| Mac panel on first open | Close the tall connected panel. Disconnect the phone while the panel is hidden. Reopen during connection or discovery. The short panel should sit directly below the menu bar and remain there as its height changes. Repeat on another display if available. |
| Mac panel already open when the phone drops off Wi-Fi | Keep the connected card visible. Turn off Wi-Fi on the phone. The top of the card should stay just below the menu bar as the panel shrinks to the connection check and switches to discovery. Restore Wi-Fi and check that the panel expands downwards. |
| Same Wi-Fi, internet unavailable | The devices reconnect automatically, show a local connection and exchange Ping and short clipboard text in both directions. No camera or Bluetooth prompt appears. |
| Turn off Wi-Fi on a connected phone and open the Mac menu | If the LAN socket stays open, the green dot should clear after two seconds without a reply. Leave the menu open. After six more seconds of silence the stale session should end. |
| During an automatic retry or a silent LAN check | Choose Bluetooth immediately on Mac. Wait past the old retry deadline, then start Bluetooth on Android and try Ping. Repeat with QR on a shared network. The buttons should stay in place across retries. |
| Cancel Bluetooth or close the QR code during a retry | Restore Wi-Fi. Check that the trusted pair can reconnect without a new code. A late response from the previous attempt must not dismiss a new invitation. |
| Slow but working Wi-Fi | Open the menu during a file transfer. The shorter deadline must stay off. Outside a transfer, a reply during the second check should restore the normal view without dropping the session. |
| Disable local discovery while leaving direct TCP available, or use a hotspot without multicast | With both apps idle, use **Show QR code** on Mac and **Scan QR code** on Android. No address entry is needed. A new pair must still compare codes. |
| Close the QR panel, wait 90 seconds or consume the code | Old codes cannot start a second connection. Declining camera access keeps nearby discovery available. |
| Android 12+ with Bluetooth on and phone Wi-Fi off | Choose Bluetooth on Mac, then in Bridgey on Android. Keep the phone awake. Both show Bluetooth. Try Ping, clipboard, battery, media and files. |
| Bluetooth with a build 51 peer | Only the original five actions are available. Toggle Find Device on the newer client. A subsequent Ping should still work. |
| Find Device on Bluetooth | Ring each device in turn, stop from either end and try revoking the feature while ringing. Check that the sound stops and Ping still works. |
| Links on Bluetooth | Offer https://example.org/ from each device. Verify no browser opens until the user chooses Open. Decline an offer and disable links for this pair to check that the pending link disappears. |
| Notifications on Bluetooth | Use a nonpersonal test notification with a reply action. Check that the Mac gets one copy, the reply arrives once, and dismissal syncs. Block its source app, then disable forwarding for the pair and repeat. Neither case should show a new alert. |
| Calls from Mac on Bluetooth | With direct calling off, request a call to a test number. Verify the confirmation prompt and dismiss it without dialling. Disable calls for the pair and check that the action disappears. Restore Wi-Fi and check for duplicate actions. |
| Call settings after upgrading from 52 | Verify the previous controls choice survives, direct dialing starts off and both choices persist independently after a restart. Turning off Calls from Mac globally resets both. |
| Call privacy on Wi-Fi and Bluetooth | With notifications allowed and controls off, verify a consented SIM and app call produces no live panel, controls, media pause or history entry. Verify a missed call alert follows notification filters. |
| Live call withdrawal | With controls on, check the panel during a consented call. Turn controls off while ringing or connected. The panel and menu actions disappear without ending the call. Reconnect and verify they remain absent. |
| File transfer on Bluetooth | With Wi-Fi off on the phone, send a nonpersonal file from the Mac, return it from Android and compare the bytes. Check an empty file and a file with a name in another language. |
| Cancel or interrupt a Bluetooth file | Cancel mid-transfer, then try Ping. Repeat with Bluetooth turned off mid-transfer. Check for partial files. Reconnect and use Retry to start again from byte zero. |
| Restore Wi-Fi during a Bluetooth transfer | The file finishes on Bluetooth. Both devices then select LAN. Verify a single saved copy and Ping. |
| File permissions and older builds | Turn off File transfer on either device or connect with an older Bluetooth build. Neither side offers a file action. Verify that basic Relay still excludes files. |
| Bluetooth discovery timeout | Leave the Mac out of Bluetooth mode. After 20 seconds, Android reports no Mac found. Start Bluetooth on the Mac and retry on the phone. A failure after discovery must give a different message. |
| Return from Bluetooth | During a Bluetooth session, restore the phone’s Wi-Fi. Leave both sessions alone. After discovery both devices should show the direct LAN route. Ping again and check for duplicate actions. |
| One-way local network | With only Mac-to-phone TCP allowed, check the Mac can reconnect after rediscovering the same phone. |
| Unreachable local service | If discovery works but the router blocks TCP in both directions, the phone should keep the existing Bluetooth session. |
| Deny Nearby devices, lose Bluetooth range or put the Mac to sleep | No stuck connection, duplicated actions or replay after reconnection. Retry Bluetooth manually. Restore Wi-Fi and check local networking. |
| Full local link restored | Check file transfer, notification forwarding, media controls, playback position and volume. Recheck [media panel expiry](testing-0.6.md#android-061-rc1-panel-regression-checks). |

Use an additional test profile for fresh-pairing tests if the original pair
is still needed. Protect pairing codes, relay codes, device addresses and
personal content in logs and screenshots.

## Wi-Fi recovery checks for builds after 48

1. Start with a verified LAN session and a successful Ping. Keep the Mac
   online. Disable Wi-Fi on Android for 30 seconds. The Mac may check the
   connection. It should only show a secure session being established once
   TCP connects. QR and Bluetooth must stay available during a retry.
2. Restore Wi-Fi without pressing Reconnect. Check LAN and Ping within 30
   seconds and repeat the cycle. Test with and without a configured but
   unreachable relay. Check for duplicate sessions and unexpected codes.
3. On a test network where only the phone can initiate a connection, check
   that the phone tries the interrupted trusted Mac after discovery. A
   working session, a lost advertisement or revoking trust must stop retries.
4. Separately test a manual reconnect from each device. In diagnostics,
   compare the LAN connection direction, any IPv4 retry, and whether a
   timeout occurred before TCP connected or during the handshake. Omit
   addresses, names and pairing material.

## Media and Ping regression checks for builds after 48

- On a connected pair, choose Music on the Mac and quit Music completely.
  Launch it again and start playback. Check how long it takes for controls
  to appear on Android, including when artwork is slow. Repeat with Spotify.
  Opening the other player must leave the selected player in control.
- Seek and adjust volume in quick succession. Check both the app and the
  Android media panel. The latest values should settle without a permission
  prompt, disappearing controls or duplicate commands. Quit the player
  while the phone is updating and verify that the controls stay gone.
- With Automation denied for a test player, check that the Mac permissions
  hint appears. Restore access and refresh. A temporary read failure should
  leave the current controls visible while Bridgey retries the read.
- Try Ping in each direction and change playback. Successful sends and
  acknowledgements should stay silent on the sender. Check the incoming
  ping on the receiver and verify that rejected commands and timeouts are
  still reported.

## Relay pass

Follow [the setup guide](../relay/README.md) on an authorized host. Verify
first certificate issuance and a successful connection from a different
network. A local Docker check alone cannot establish internet reachability.

- Before setup, expand the paired phone and **Use my own relay**. Check
  for a labelled, bordered input in light and dark mode. Try **Paste**
  with unrelated text and then a valid code. Only the valid code should
  populate the masked input. Nothing is sent until the user submits it.
  Keep an existing relay configured when testing an in-place update.
- Leave relay unconfigured, then decline one setup request. Both cases
  must allow LAN use without dialing the relay.
- Remove the relay on the Mac only. With the old profile still present on
  Android, try setting it up again from that Mac. Build 54 shows a generic
  setup failure. With both clients updated past 54, the Mac should explain
  how to remove the existing relay on the phone. Check that the old profile
  and its permissions remain unchanged. After removing the relay on the
  phone, repeat setup over LAN without forgetting the paired device.
- Approve the correct server while on the LAN. Switch the phone to mobile
  data. Verify the hostname and exchange Ping, clipboard and battery data.
  Confirm that no file, call, media or notification traffic crosses the basic relay.
- Cancel the **More features over relay** prompt on Android. Verify basic
  mode, then confirm for the named host. Wait for the relay to reconnect.
  Check the mode after restarting both clients and with a build 53 peer.
- Test file integrity in both directions with synthetic data. Try links,
  media controls, Ring and Stop, a test notification and reply, and a call
  request to a consenting tester with direct dialing off. Check the call
  status switch and app filters. Disable individual features on either side.
- Revoke extended access during a transfer. The relay should reconnect
  with basic features and no partial file should be published. Removing
  and adding the server again must require a new grant.
- Interrupt a LAN transfer during the network change. It must not resume
  over mobile data. When Wi-Fi returns, confirm a fresh direct connection.
- Stop the server, rotate the access code and revoke the route on each
  endpoint. Confirm that local pairing still works and that **Turn off
  Bridgey** on Android stops all connection attempts.

## Return from relay to Wi-Fi

For regression testing, start with a trusted pair and a working
self-hosted relay. Use Ping to check the route before and after each change.
Leave Bluetooth off and avoid manual reconnection during these checks.

1. With the phone on mobile data and the Mac on Wi-Fi, wait for the relay
   hostname on both devices. Join the same Wi-Fi from the phone. Expect
   LAN on both devices without a new code. Check one Ping in each direction.
2. Repeat with local discovery available before the relay connects. Block
   direct TCP on port 42458 in a test network while allowing discovery and
   relay traffic. Verify that Ping still works through the relay. Restore
   direct TCP without changing the address. Allow up to one retry interval
   (60 seconds) plus the time needed to reconnect.
3. Allow only the Mac to initiate a LAN connection. After the Mac discovers
   the phone, check that it tries the reverse direction and restores LAN.
4. While direct TCP is blocked, remove the phone from Wi-Fi or turn off
   Bridgey. A pending retry must stop. A nearby second device must never
   take over the session. Repeat the Bluetooth and QR checks above.
5. On extended relay, start a transfer while the phone is on a different
   network. Rejoin Wi-Fi during the transfer with only Mac-to-phone TCP
   available. Confirm that the transfer finishes on relay and that the Mac
   then retries LAN without a new discovery event. Repeat with cancellation.
   Never switch while a second transfer is still active.
