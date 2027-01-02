# Remote input device checks

Use Mac 67 with Android 65 or later compatible builds. Record the
commit, device models, OS versions, foreground app and result for each check.
Use a blank test document. Keep the Mac keyboard within reach.

## Permissions and stopping

1. Pair the phone and Mac. With default settings, confirm there is no remote
   control card on Android and Bridgey never prompts for Accessibility.
2. Start view-only screen sharing. Confirm this does not enable pointer or
   keyboard access. Stop sharing. Repeat with the other device as sender.
3. Enable Mac remote control on Android and Remote control on the Mac.
   Confirm that the global Mac switch alone grants no access. Under Paired
   devices, allow only this phone. Decline the macOS input permission and
   check the explanation on Android. On macOS 27.3, repeat with only one
   selected app allowed under **Privacy & Security → System & App Protection
   Override**. When macOS denies event posting, the Mac should refuse the
   session without showing the green indicator or prompting for more access.
   Check **Pointer and keyboard** in Bridgey and the refused session in the
   Mac log. If testing with system-wide control on a trusted test Mac,
   return to Bridgey and check that no commands replay. If **Pointer and
   keyboard** still reports missing permission after the grant, use
   **Quit Bridgey** from the Mac menu bar, reopen the installed app and
   check the status again. Start a new session on the phone. For text input,
   click in an empty TextEdit document until the insertion point blinks,
   enter a test string on the phone and press **Type**.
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
| Click inside a fresh VS Code terminal prompt. Send `x` and then `abc` using Type. Clear the test letters without pressing Return. | The prompt shows `xabc` once. The terminal runs no command. |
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
