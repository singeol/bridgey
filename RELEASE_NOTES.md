# Bridgey 0.11.0 · build 68

Share a single Mac window with your phone, show your phone screen on
your Mac, or use Android as a trackpad and keyboard. These features work
on a direct local network. You do not need a Bridgey account.

## What's new since 0.7.0

- Pick a display or window, change the source during a share and drag the
  controls between monitors. Choose Speed or Quality. Compatible hardware
  can stream adaptive H.265 at up to 30 FPS. Video is silent.
- Use Android to click, scroll, drag, type or advance slides. Enable Remote
  control on both devices, grant it to the paired phone and check Pointer
  and keyboard on the Mac. If you have already granted access, quit and
  reopen Bridgey. Stop on Mac or press Control-Option-Escape to revoke it.
- On Android 14+, optionally allow Mac taps and swipes during one full-screen
  share. Android Accessibility and separate approval on the phone are required.
  Stop sharing to end that session. Viewing alone grants no control.
- Select an app language, search notification sources and manage paired devices.
- File transfers use authenticated binary blocks. See the [loopback measurements](https://bridgey.ai/benchmarks/)
  for byte counts and timings on one computer. Actual network speeds vary.

## Upgrade both devices

Install **Bridgey-Android.apk** on Android 8+. On an Apple silicon Mac
with macOS 13+, quit Bridgey and replace it using **Bridgey-macOS.dmg**
or **Bridgey-macOS.zip**. Install over existing copies to retain pairing.
The Mac package uses an ad hoc signature and is not notarized by Apple.
Check the published SHA-256 files before installing.

New sessions use hybrid P-256 and ML-KEM-768 key establishment. Device
signatures still use P-256. A saved 0.7 pair can approve one legacy LAN
session at a time for up to 30 days after first launch of the updated
client. This older mode lacks post-quantum protection. It ends for the
pair on the first successful hybrid connection. New pairs should update
both devices first. The server for a [self-hosted relay](https://github.com/singeol/bridgey/blob/v0.11.0/relay/README.md)
remains optional.

## Scope of testing

On a Galaxy S25+ and Mac, pre-release checks covered screen sharing,
rotation and pause on lock, window switching, two displays, gesture
control, typing and disconnects. Presentation app coverage, large-file
tests and the full physical transport matrix remain incomplete.
The hybrid protocol has not received an independent security audit.
Review [permissions and limitations](https://github.com/singeol/bridgey/blob/v0.11.0/SECURITY.md)
before granting control. Keep sensitive windows and notifications out of shares.

[Volunteer for Google Play testing](https://bridgey.ai/testing/) · [Privacy](https://bridgey.ai/privacy/)

Built with the assistance of [OpenAI Codex](https://openai.com/codex/).
