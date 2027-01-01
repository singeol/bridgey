# Remote input device checks

Use Android and macOS development builds from the same commit. Record the
commit, device models, OS versions, foreground app and result for each check.
Use a blank test document. Keep the Mac keyboard within reach.

## Permissions and stopping

1. Pair the phone and Mac. With default settings, confirm there is no remote
   control card on Android and Bridgey never prompts for Accessibility.
2. Start view-only screen sharing. Confirm this does not enable pointer or
   keyboard access. Stop sharing. Repeat with the other device as sender.
3. Enable Mac remote control on Android and Remote control on the Mac.
   Confirm that the global Mac switch alone grants no access. Under Paired
   devices, allow only this phone. Deny Accessibility once and check the
   explanation on Android. Grant access and open Remote control again.
4. Confirm the Mac indicator names the phone and stays visible over a
   full-screen presentation. Press Stop while dragging. The button releases,
   the indicator disappears and the phone loses its grant. Start again on
   Android must fail until the phone is allowed again on the Mac.
5. Repeat using Control-Option-Escape with another app in front. If that
   shortcut is already taken, Bridgey must refuse to start a session.
6. With a second paired phone, check that the first phone's grant never
   applies to the other. Forget the first phone and pair it again. Its
   previous grant must be gone.

## Input and connection lifecycle

| Action | Expected result |
| --- | --- |
| Move between displays, single and double tap, two-finger tap, scroll and drag | Pointer stays on a display. Clicks land at the final pointer position. No button remains pressed. |
| Send a short line with Cyrillic and emoji, then Shift-Tab and Return | The focused test document receives the text once. The keys are separate actions. |
| Switch to Slides, hold and move the laser, lift, then switch back | Only the dot moves. It disappears on release and on leaving Slides. |
| Test previous, next, start, black and end in Keynote and PowerPoint, then in Google Slides | Record shortcuts that behave differently by app. With volume keys enabled, they change slides only on the Slides screen. |
| Leave the phone screen, turn off the display, then return | Control ends. Restart requires a deliberate action on Android. |
| Disable either feature, revoke Accessibility or disconnect during a drag | The session ends and the indicator, laser and held buttons clear. Reconnecting does not resume input. |
| Interrupt the network without closing the socket | After six seconds without valid input the Mac stops accepting commands. Late motion cannot revive the session. |
| Switch to Bluetooth, then to extended Relay | The existing session ends. Remote input and screen sharing remain unavailable on both routes. |
| Return to LAN after leaving the remote screen | No input resumes. Start a new session and check Ping and clipboard after stopping. |
| Review the Mac remote control log and clear it | Entries show device, timing, reason and counts. No typed text, key names or positions appear. Clear removes the entries. |

These checks require hardware. The shared vectors in
[`remote-input-v1.json`](../protocol/test-vectors/remote-input-v1.json) exercise
the message formats on both platforms. The automated host tests use a fake
event injector and a fake indicator.
