# Bridgey distribution checklist

## Before submission

- [ ] Complete the [paired-device tests](testing-0.7.md) with a matching Mac and Android build. Record failures, versions and the selected player.
- [ ] Check the public downloads, support contact and privacy notice before entering the URLs in either console. The proposed [privacy page](../website/privacy/index.html) must be live at https://bridgey.ai/privacy/ first.
- [x] Capture Android screenshots with fictional content in an isolated emulator. Review both themes for personal information.
- [ ] Capture matching macOS screenshots with fictional content.
- [ ] Review the final data flows and permission disclosures against the binaries. Check the store privacy forms with the account holder.
- [x] Reserve build 35 on both platforms for GitHub release 0.6.0.
- [ ] Choose higher build numbers for subsequent store uploads.

## Android

1. [Register in Play Console](https://support.google.com/googleplay/android-developer/answer/6112435?hl=en) and verify the account. Confirm the application ID `dev.bridgey.android` is available.
2. Agree on [Play App Signing](https://developer.android.com/studio/publish/app-signing) before the first upload. To permit updates over existing GitHub APKs, keep the same app signing certificate. Check the SHA-256 digest on a Play-installed test APK. Never replace the direct APK key with an upload key.
3. The manual Verify Android Release workflow produces an AAB for validation with the current release key. After registering a separate upload key, provide a separate Play signing configuration and pin its upload certificate for the AAB only. The APK must keep its original certificate.
4. Explain the foreground connected-device service, optional phone controls and notification listener. Demonstrate pairing, background connection, user-visible controls and how to stop the service. Check the [SMS and call log scope](sms-call-policy.md).
5. Start internal testing. For a new personal account, [closed testing](https://support.google.com/googleplay/android-developer/answer/14151465?hl=en) requires at least 12 testers continuously opted in for 14 days before applying for production access. Each tester needs a compatible Mac.

## Mac

1. [Enroll with Apple](https://developer.apple.com/programs/enroll/). For website downloads, follow the [Developer ID rehearsal](releasing.md) and verify the downloaded DMG and ZIP on a fresh Mac.
2. For the Mac App Store, reserve an available bundle identifier, set up Apple Distribution and installer signing with the appropriate provisioning profile and create a separate sandboxed target. The current direct build has no App Sandbox entitlement. Review [guideline 2.4.5](https://developer.apple.com/app-store/review/guidelines/#software-requirements).
3. Test inbound and outbound local networking, Bonjour discovery, persistent access to the chosen downloads folder, Keychain access, login item registration and the notification extension points in the sandbox. Confirm which Apple events each player permits. Review Accessibility for Yandex Music separately. Exclude unsupported controls from the store build and listing if necessary.
4. Verify the signed package with App Store Connect and test via TestFlight before requesting review. A notarized Developer ID disk image is for direct distribution.

## Draft listing

**Bridgey**

Send files and clipboard text between Android and Mac over local Wi-Fi.

Install Bridgey on both devices, connect to the same network and compare
the pairing codes. Share a picture from your gallery, paste an address on
your Mac or ring a misplaced phone. Choose which Android notifications to
forward and reply when the app offers a quick reply. Optional call controls
keep audio on your phone or headset. No Bridgey account is required.

**Русский**

Передавайте файлы и текст между Android и Mac по локальной сети Wi-Fi.

Установите Bridgey на оба устройства, подключитесь к одной сети и сверьте
коды. Отправьте фото из галереи, вставьте адрес на Mac или найдите телефон
по звуку. Выберите приложения для пересылки уведомлений. Если доступен
быстрый ответ, отправьте его с Mac. При управлении звонками звук остаётся
на телефоне или гарнитуре. Аккаунт Bridgey не нужен.

## Reviewer walkthrough for build 48

No account, payment or login is required. Install Mac build 48 from https://bridgey.ai/testing/mac/ on an Apple silicon Mac with macOS 13+. Open Bridgey 48 on both devices on the same Wi-Fi. Allow local network access. On Android select Mac under Nearby. Compare the six digits and confirm on the Mac if they match. Tap Ping on Android. Allow optional permissions when testing each feature. The guide covers QR, Bluetooth and optional self-hosted relay setup.

## Data safety review before the closed test

Check the [Data safety form](https://support.google.com/googleplay/android-developer/answer/10787469)
against the final Play build and all active tracks. See the [public notice](https://bridgey.ai/privacy/).

- Local discovery announces a temporary UUID and a rotating recognition hint
  by multicast while Bridgey is on. A paired device can associate the hint
  with a saved identity. The hint is pseudonymous and visible on the LAN.
  Treat it conservatively as a device identifier when reviewing the blanket
  encryption claim. Turning off Bridgey stops discovery along with the service.
- Encrypted content is readable only on the two devices. A configured relay
  sees a pair token, addresses, roles, timing and traffic volume. The supplied
  server handles messages in memory. Hosting logs can outlive a session.
  Check metadata separately from end-to-end encrypted content.
- The [Play update API](https://developer.android.com/guide/playcore/in-app-updates)
  runs on request. Google documents encrypted device metadata, version and
  app module/asset inventory with a retention period. Check whether a field
  identifies a device. Module inventory is specific to Bridgey. Direct installs
  query GitHub over HTTPS. No app usage analytics SDK is included.
- Use app functionality for connection and update requests. Distinguish an
  optional request from automatic discovery. User-initiated transfer and
  service-provider exemptions require separate review for sharing. Review
  installed build behavior before certifying any declaration.
