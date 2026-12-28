# Bridgey distribution checklist

## Before submission

- [ ] Complete the [paired-device tests](testing-0.6.md) with a matching Mac and Android build. Record failures, versions and the selected player.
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

## Reviewer walkthrough

Use an Android phone and Apple Silicon Mac on one LAN that allows direct
connections. Open the Mac menu-bar app, select the phone, confirm matching
codes on both devices and share a small file from Android. Repeat with
optional phone and notification access denied. Include a working companion
download link for the exact review version before submission.
