# Distribution

| Way to share | Paid Apple account? | Build with |
|---|---|---|
| Your own iPhone | No, renew every 7 days | Xcode or `scripts/refresh.sh` |
| AltStore, SideStore and similar | No, each person signs it with their own account | `scripts/make-ipa.sh` |
| TestFlight and the App Store | Yes | `scripts/archive.sh` |

An [Apple Developer Program](https://developer.apple.com/programs/) membership costs US$99 a year.

## Unsigned `.ipa`

`scripts/make-ipa.sh` creates `build/BeautyCam.ipa`. Pushing a tag such as `v1.0.0` builds the same file on GitHub and publishes it as a release.

It can't be installed until a tool such as AltStore signs it. The app has two extensions, so it uses three app IDs. Installing this way hasn't been tested yet.

## App Store and TestFlight

Already in the project: a [privacy manifest](../CameraCore/PrivacyInfo.xcprivacy), a [privacy policy](PRIVACY.md), permission texts, the encryption
declaration, the category, icons, and iPhone and iPad support. Archives also leave out the 7-day expiry notice.

**Before the first upload**

- [ ] Join the Apple Developer Program and set that team in `Config/Local.xcconfig`.
- [ ] Choose a store name. It must be unique, and another company already has a beauty camera called BeautyCam. Set the same name in `APP_DISPLAY_NAME`.
- [ ] Choose the final bundle ID. It can't change after the first upload.
- [ ] Create the app in [App Store Connect](https://appstoreconnect.apple.com).

**For every upload**

1. Set `MARKETING_VERSION` in `Config/App.xcconfig`.
2. Run `scripts/archive.sh 2`, with a new build number each time. You can also use **Product > Archive** in Xcode.
3. Upload `build/export/BeautyCam.ipa` with Apple's Transporter app.
4. Test it with TestFlight, then submit it for review.

**In App Store Connect**

- **App Privacy:** Data Not Collected.
- **Privacy policy URL:** the address of [PRIVACY.md](PRIVACY.md) on GitHub.
- **Screenshots:** take them on a device, with the permission of anyone shown. Both iPhone and iPad sets are needed.
- **Review notes:** explain that face and depth data are processed on the device, only for effects and framing, and never stored.

**Check before submitting**

- The photo button opens Photos with `photos-redirect://`, an address Apple doesn't document. Review could object to it.
- The layout follows Apple's Camera closely. Keep your own name and icon, and don't use Apple's.

### Draft listing

> **Subtitle:** Live beauty for photo and video
>
> **Description:** See your best look before you take the picture. Smooth and lighten skin, shape your face and blur the background, with a slider for each effect.
> Take photos, portraits and videos with zoom, timer, grid and Live Photos, and open the camera right from the Lock Screen.
> Everything happens on your device. No account, no ads, no tracking.
>
> **Keywords:** beauty,camera,selfie,portrait,skin,smooth,blur,filter,photo,video
