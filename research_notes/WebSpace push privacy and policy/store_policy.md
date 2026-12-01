# Store policy for relaying hosted sites' Web Push as native notifications (Google Play, F-Droid, App Store)

Scope: WebSpace lets each hosted site call `PushManager.subscribe()`. On Android the push arrives through UnifiedPush, optionally FCM in the `fmain` (Play) flavor. The app decrypts it and posts a native notification attributed to the site. A WorkManager-started engine handles a dead app, and no foreground service is used. On iOS it would need a project-run APNs relay plus a Notification Service Extension (NSE).

Policy text was fetched on 2026-12-01. Apple's guidelines page showed no "last updated" date in the fetched text. Google's help pages show only a ©2026 footer.

## Google Play

### Takeaway
**Verdict: allowed with conditions (inference).**

- No Play policy I read forbids:
  - a non-FCM push transport;
  - notifications posted on behalf of third-party sites;
  - decrypting push locally.
- The conditions that matter:
  1. **Spam / webview.** WebSpace must not read as a "webview of a website without permission". The user picks the sites, so the app is a browser-like container, not a wrapper of one named site. Store listing, screenshots and description should say so.
  2. **Data safety form.** Declare off-device transfers honestly:
     - the push endpoint registered with a site;
     - any FCM token sent to a rewrite proxy;
     - any data sent to a project-run gateway.
     Payload contents can likely be left out when they are end-to-end encrypted.
  3. **Foreground service declaration.** It applies only if one is used, and the project forbids one.
  4. **Device and Network Abuse.** Do not bypass power management.
- I found no hard blocker.

### Cited Findings

**Spam / webview**
- Intro: "We don't allow apps that spam users or Google Play, such as apps that send users unsolicited messages or apps that are repetitive or low-quality." — [Spam, Play Console Help](https://support.google.com/googleplay/android-developer/answer/9899034?hl=en)
- Webview Spam: "We don't allow apps whose primary purpose is to drive affiliate traffic to a website or provide a webview of a website without permission from the website owner or administrator." — [Spam](https://support.google.com/googleplay/android-developer/answer/9899034?hl=en)
- Webview Spam examples: "Apps whose primary purpose is to provide a webview of a website without permission", illustrated by "'Ted's Shopping Deals' and it simply provides a webview of Google Shopping." — [Spam](https://support.google.com/googleplay/android-developer/answer/9899034?hl=en)
- Repetitive Content: "We don't allow apps that merely provide the same experience as other apps already on Google Play. Apps should provide value to users through the creation of unique content or services." — [Spam](https://support.google.com/googleplay/android-developer/answer/9899034?hl=en)
- Limited Functionality: "We do not allow apps that only have limited functionality and content", for example "Apps that are static without app-specific functionalities". — [Functionality, Content, and User Experience](https://support.google.com/googleplay/android-developer/answer/9898783)
- Google's 2020 guidance says webview apps whose primary purpose is driving traffic, rather than providing engaging app experiences, are webview spam and are removed from Play. This is from a search summary of the blog post, not quoted directly. — [Android Developers Blog, Oct 2020](https://android-developers.googleblog.com/2020/10/developer-tips-and-guides-common-policy.html)

**Notifications**
- The Spam page has no clause on notifications sent on behalf of third parties, and none on push content. — [Spam](https://support.google.com/googleplay/android-developer/answer/9899034?hl=en)
- Deceptive Behavior's only notification rule: "Don't display ads that mimic system notifications or warnings, making them appear as a part of the device's OS." — [Deceptive Behavior](https://support.google.com/googleplay/android-developer/answer/9888077)
- Device and Network Abuse on notifications: it prohibits "Apps that use the full-screen intent permission to force user interaction with disruptive ads or notifications". — [Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/9888379?hl=en)

**Device and Network Abuse**
- Code from outside Play: "an app may not download executable code (such as dex, JAR, .so files) from a source other than Google Play. This restriction does not apply to code that runs in a virtual machine or an interpreter … (such as JavaScript in a webview or browser)". — [Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/9888379?hl=en)
- Power management: it prohibits "Apps that are not eligible for allowlisting and attempt to bypass system power management." — [Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/9888379?hl=en)
- Terms of service: it prohibits "Apps that access or use a service or API in a manner that violates its terms of service." — [Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/9888379?hl=en)

**Foreground services**
- "Declare foreground service type(s) in your manifest. You must do this for each foreground service you intend to use." Apps targeting Android 14+ must also declare them on the App content page in Play Console.
- specialUse is allowed only "In limited scenarios, if your use case meets the other characteristics required for foreground service usage", and "All foreground service types are subject to review."
- The page does not mention WorkManager or `setForeground`.

Source: [Understanding foreground service and full-screen intent requirements](https://support.google.com/googleplay/android-developer/answer/13392821?hl=en)

**Data safety: definitions** — all from [Data safety section help](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)
- "Collect" means transmitting data off the user's device, including data sent by libraries or SDKs.
- "Sharing" means transferring user data to a third party.
- Exempt from sharing:
  - transfers to a service provider that "processes user data on behalf of the developer and based on the developer's instructions";
  - transfers "to a third party based on a specific user-initiated action";
  - transfers made after prominent disclosure and consent;
  - fully anonymized data.
- "Ephemeral" processing must still be included in the form but is not shown in the Data safety section.
- End-to-end encryption: data sent off device need not be disclosed if it is "unreadable by you or anyone other than the sender and recipient".
- Data "only processed locally on the user's device and not sent off device does not need to be disclosed."
- "Device or other IDs": "Identifiers that relate to an individual device, browser or app". Examples include Firebase installation IDs.

**Third-party push on Play**
- ntfy is on Google Play and on F-Droid. The two releases are "largely identical" except the F-Droid flavor does not use Firebase. Firebase is used only for the main host ntfy.sh, and only in the Play flavor. (Search summary of ntfy docs.) — [ntfy docs: phone](https://docs.ntfy.sh/subscribe/phone)
- ntfy's docs list Tusky as an integration. (Search summary.) — [ntfy integrations](https://docs.ntfy.sh/integrations/)
- The embedded FCM distributor gives a UnifiedPush app an FCM fallback when no distributor is installed. It uses the proprietary Google library, so it "cannot be included on app stores like F-Droid". A FOSS variant exists but is marked deprecated at 1.0.1 on Maven Central. — [UnifiedPush embedded FCM distributor](https://unifiedpush.org/kdoc/embedded_fcm_distributor/); [Maven: foss-embedded-fcm-distributor](https://central.sonatype.com/artifact/org.unifiedpush.android/foss-embedded-fcm-distributor)

### Inferences

**Third-party transports**
- Using UnifiedPush or ntfy instead of FCM is not restricted by any Play clause I read. ntfy itself, a UnifiedPush distributor, ships on Play. The Play policies regulate behavior (spam, abuse, power management), not which push transport is used.

**Webview spam**
- The clause targets apps whose primary purpose is a webview of a site without permission. WebSpace has no fixed site, and users add their own.
- Risk: a reviewer may misread demo data or screenshots of branded sites as wrapping third-party sites.
- Mitigation: screenshots with neutral or own sites, and a listing that describes a user-configured multi-site browser.
- Relaying a site's push is the user's own subscription to that site. It is not unsolicited messaging by the developer, so the Spam intro ("send users unsolicited messages") should not apply. Each subscription must be user-initiated, via the site's permission request plus WebSpace's per-site toggle.

**Data safety form**
- Push payloads: RFC 8291-encrypted end to end between the site's server and the device, and unreadable by any intermediary. They fall under the E2E exemption.
- Push endpoint URL / token sent to the site: this is a transfer "based on a specific user-initiated action" (the user enabling notifications for that site), so it is likely exempt from "sharing". It is still an off-device transmission of an app-instance identifier.
- Conservative answer: declare "Device or other IDs" as collected for "App functionality". This applies where any WebSpace-run server sees it: a FCM rewrite proxy or a gateway.
  - fdroid flavor with a user-chosen distributor: WebSpace itself sends nothing to its own servers.
  - fmain flavor with the embedded FCM distributor: Firebase's SDK and the FCM token are a third-party SDK collecting IDs. That has to be declared for that flavor.
- Privacy policy: Play requires one for apps handling personal/sensitive data. I did not fetch the User Data policy page (see Gaps). It should name:
  - the push transport (FCM, the distributor, ntfy.sh if suggested);
  - that endpoints go to the sites the user subscribes to.

**POST_NOTIFICATIONS**
- This is an ordinary runtime permission on Android 13+. I found no Play declaration form for it. The design requirement is to ask in context, per site, when the user enables notifications.

**WorkManager and foreground services**
- WorkManager expedited work on Android < 12 runs as a foreground service via `getForegroundInfo`. If WebSpace calls `setExpedited`, it must declare an FGS type in the manifest, and for targetSdk 34+ in the App content declaration. That would also conflict with the project's own rule (NOTIF-015).
- Non-expedited `OneTimeWorkRequest` avoids it. This mechanism is not in the cited Play page and comes from general knowledge (unverified here).

### Gaps
- I did not fetch Play's **User Data** policy page or the **Permissions and APIs that Access Sensitive Information** page. So I have no exact clause on privacy policy requirements or on a POST_NOTIFICATIONS-specific rule (I believe there is none).
- I did not verify whether Tusky's or Element's Play builds include UnifiedPush. A search found no source on Tusky's Play build. Confirmed Play precedent for UnifiedPush: ntfy (a distributor). I did not verify DAVx5 or Element on Play.
- I found no Play policy text on posting notifications attributed to third-party content sources. Silence is not permission. This is the weakest point and worth a pre-submission policy question if Play escalates.

## F-Droid

### Takeaway
**Verdict: allowed (fdroid flavor), provided it contains no Firebase/Play Services library.**

- UnifiedPush support does not earn an anti-feature in practice:
  - Tusky shows none.
  - Sunup (a distributor on Mozilla's autopush) shows none.
  - Element's NonFreeNet is for its default integration manager, not push.
- An FCM path only in `fmain` matches F-Droid's rule that upstream may "implement either a FLOSS alternative or a build flavour that does not require these dependencies".
- Risk: if WebSpace defaults to or promotes one hosted push server, NonFreeNet would not apply because ntfy and autopush are free software (inference). Defaulting to a hosted service may still invite a reviewer question; the closest rule is Tethered Network Services.

### Cited Findings

**Inclusion Policy** — [F-Droid Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/)
- "proprietary tracking or advertising libraries and analytics tools such as Google Play Services and Firebase" are strictly forbidden in all applications.
- "Upstream developers must implement either a FLOSS alternative or a build flavour that does not require these dependencies".
- "Apps which fail to rebuild (such as requiring Play Services) or contain undisclosed anti-features will receive a rejection."
- The Inclusion Policy page says nothing on push notifications, UnifiedPush or network services.

**Anti-Features** — [F-Droid Anti-Features](https://f-droid.org/docs/Anti-Features/)
- NonFreeNet: "applied to apps that promote or depend entirely on a proprietary network service."
- NonFreeDep: "applied to apps that require things that are not Free Software in order to run", for example an app that "doesn't run, or is not useful, unless you have Google Maps installed."
- Tracking: apps that "track you and/or report your activity to somewhere, either without your permission or by default". It is not applied to opt-in features that are off by default.
- Tethered Network Services: not applied where there is "a simple configuration option that allows pointing the app to a running instance of an alternative" server. (Fetch summary.)
- The page does not mention Firebase, FCM or UnifiedPush.

**FCM library**
- F-Droid's own blog on FCM: "Push notifications with Google (via microG) require the use of a proprietary library … F-Droid deny this library, which is fair given that their purpose is to promote free software". It also says FCM can be used without the Google lib (a Molly issue). — [F-Droid: 5 years of UnifiedPush (2026-01-08)](https://f-droid.org/en/2026/01/08/unifiedpush-5-years.html)
- The same post calls Sunup "a distributor using Mozilla's push server, autopush" and names UnifiedPush apps: FluffyChat, Fedilab, Element, a Tox app, FMD, SimpleX, Nextcloud. — [F-Droid blog](https://f-droid.org/en/2026/01/08/unifiedpush-5-years.html)

**Package labels**
- Tusky on F-Droid: no anti-features shown. Its description says "Completely open-source - no non-free dependencies like Google services." — [F-Droid: Tusky](https://f-droid.org/en/packages/com.keylesspalace.tusky/)
- Element (im.vector.app) on F-Droid: one anti-feature, NonFreeNet. The reason given is the "Add Matrix apps" button linking by default to the proprietary scalar.vector.im integration manager; it is not about push. — [F-Droid: Element](https://f-droid.org/en/packages/im.vector.app/)
- Sunup on F-Droid ("UnifiedPush distributor using Mozilla's push server"): no anti-features shown. — [F-Droid: Sunup](https://f-droid.org/en/packages/org.unifiedpush.distributor.sunup/)
- The UnifiedPush FAQ does not discuss F-Droid or anti-features. — [UnifiedPush FAQ](https://unifiedpush.org/users/faq/)

### Inferences
- Push-only use of Mozilla's hosted autopush is not labelled NonFreeNet for Sunup. autopush is MPL-2.0 (per earlier transports notes), and ntfy is free software too. So pointing users at ntfy.sh or autopush should not trigger NonFreeNet.
- "Depend entirely" is not met when the user picks the distributor. Push is also an optional feature of WebSpace.
- The FOSS embedded-FCM variant, deprecated per Maven, would be the only way to offer FCM in the fdroid flavor. Leaving FCM to `fmain` alone is simpler and clearly compliant.
- A WebSpace-run relay or gateway in the fdroid flavor:
  - If it is free software and the user can change it, it fits Tethered Network Services' exemption.
  - If it is on by default and reports anything, it could draw the Tracking label unless it is opt-in.

### Gaps
- I did not check Molly's or IronFox's labels. Molly is distributed from its own F-Droid repo, and IronFox's labels were not fetched.
- I found no F-Droid decision that explicitly addresses UnifiedPush or a default ntfy.sh server. The conclusions rest on the definitions and on the labels of comparable apps.

## Apple App Store

### Takeaway
**Verdict: allowed with conditions (inference); the highest review risk of the three.**

- No guideline forbids relaying third-party sites' notifications through the developer's own APNs provider, or decrypting in an NSE.
- The relevant rules:
  - 4.5.4: push must not be required, and not used for unconsented marketing.
  - 5.1.1 and 5.1.2: a privacy policy covering the relay, and consent before sharing data with third parties (the sites and the relay).
  - 4.2 / 4.2.2: minimum functionality versus "web clippings, content aggregators".
  - 2.5.6: WebKit, which is already met.
  - 5.2.2: permission to display third-party content "upon request".
- There is no clear precedent. Firefox iOS uses autopush via APNs only for Mozilla's own services, not arbitrary websites.
- Likely review questions:
  - What the relay server stores.
  - Whether notifications can carry marketing (sites' promotional pushes) and how opt-in/opt-out works.
  - Whether the app is more than a repackaged website.

### Cited Findings

**Push and background** — [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- 4.5.4 Push Notifications: "Push Notifications must not be required for the app to function, and should not be used to send sensitive personal or confidential information. Push Notifications should not be used for promotions or direct marketing purposes unless customers have explicitly opted in to receive them via consent language displayed in your app's UI, and you provide a method in your app for a user to opt out from receiving such messages. Abuse of these services may result in revocation of your privileges."
- 2.5.4: "Multitasking apps may only use background services for their intended purposes: VoIP, audio playback, location, task completion, local notifications, etc."

**Web content**
- 2.5.6: "Apps that browse the web must use the appropriate WebKit framework and WebKit JavaScript. You may apply for an entitlement to use an alternative web browser engine in your app."
- 4.7 (the intro, at minimum): "Apps may offer certain software that is not embedded in the binary, specifically HTML5 and JavaScript mini apps and mini games … You are responsible for all such software offered in your app, including ensuring that such software complies with these Guidelines and all applicable laws."
- 4.2: "Your app should include features, content, and UI that elevate it beyond a repackaged website. If your app is not particularly useful, unique, or 'app-like,' it doesn't belong on the App Store."
- 4.2.2: "Other than catalogs, apps shouldn't primarily be marketing materials, advertisements, web clippings, content aggregators, or a collection of links."
- 5.2.2: "If your app uses, accesses, monetizes access to, or displays content from a third-party service, ensure that you are specifically permitted to do so under the service's terms of use. Authorization must be provided upon request."

**Privacy and data use** — [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- 5.1.1(i): "All apps must include a link to their privacy policy in the App Store Connect metadata field and within the app in an easily accessible manner." The policy must:
  - "Identify what data, if any, the app/service collects, how it collects that data, and all uses of that data";
  - "Confirm that any third party with whom an app shares user data … will provide the same or equal protection of user data";
  - "Explain its data retention/deletion policies and describe how a user can revoke consent and/or request deletion of the user's data."
- 5.1.1(ii): "Apps that collect user or usage data must secure user consent for the collection … Apps must also provide the customer with an easily accessible and understandable way to withdraw consent."
- 5.1.1(iii): "Apps should only request access to data relevant to the core functionality of the app and should only collect and use data that is required to accomplish the relevant task."
- 5.1.2(i):
  - "You must clearly disclose where personal data will be shared with third parties … and obtain explicit permission before doing so."
  - "Data collected from apps may only be shared with third parties to improve the app or serve advertising."
  - "Your app may not require users to enable system functionalities (such as push notifications …) in order to access functionality".
- 2.3: metadata "including privacy information … accurately reflect the app's core experience".

**Privacy nutrition labels** — [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)
- "Collect": "transmitting data off the device in a way that allows you and/or your third-party partners to access it for a period longer than what is necessary to service the transmitted request in real time."
- "if an authentication token or IP address is sent on a server call and not retained, or if data is sent to your servers then immediately discarded after servicing the request, you do not need to disclose this".
- "Data that is processed only on device is not 'collected' and does not need to be disclosed".
- Device ID is defined as "Such as the device's advertising identifier, or other device-level ID".
- The page has no explicit end-to-end-encryption exemption. The nearest is that payment data the developer "never [has] access to" is not collected.

**Precedent: Firefox iOS**
- The NSE "intercepts encrypted payloads from Autopush, decrypting them … before displaying them", with Autopush bridging to APNs. Its sender is Firefox Accounts (Sync), not websites. (Search summary.) — [firefox-ios wiki: Notification Service and Push](https://github.com/mozilla-mobile/firefox-ios/wiki/Notification-Service-and-Push)
- Mozilla's support page (search summary) says only Mozilla's applications are enabled to use WebPush on iOS. — [Mozilla: Web Push notifications in Firefox](https://support.mozilla.org/kb/push-notifications-firefox)
- Apple's own Web Push for websites is for Safari and Home Screen web apps. An Apple DTS engineer said it does not work in WKWebView apps (from the earlier transports notes). — [Apple Developer Forums 728537](https://developer.apple.com/forums/thread/728537)

### Inferences

**The relay**
- An APNs relay run by the project is the developer's own push provider, which APNs is designed for. Nothing in 4.5.4 limits whose content the notification carries.
- The content originates from sites the user subscribed to. So:
  - Promotional site pushes need WebSpace's own in-app opt-in and opt-out, per site, to satisfy 4.5.4's "explicitly opted in … via consent language displayed in your app's UI".
  - The relay must not be required for the app to function (4.5.4; 5.1.2 "may not require users to enable … push notifications").
- 4.5.4 also says push "should not be used to send sensitive personal or confidential information". Payloads are encrypted end to end to the NSE, which is the strongest available mitigation. Reviewers cannot see payloads, but a chat or bank site's notifications are arguably "sensitive". Payload encryption, and the relay not retaining payloads, should be stated in review notes.

**Privacy policy and label**
- The privacy policy (5.1.1(i)) must describe the relay:
  - what it stores (APNs device token, push endpoint ↔ token mapping, sender VAPID keys?);
  - retention, and how to delete a subscription.
- It must state that the push endpoint is sent to the sites the user enables, which are third parties under 5.1.2(i). Asking per site, the moment the site asks, is the explicit permission.
- Nutrition label: the relay retains the APNs device token and the endpoint mapping for the life of a subscription. That is "collect" of a Device ID (or User ID) for App Functionality, not linked to identity if no account exists. Encrypted payloads discarded after forwarding fall under the "immediately discarded after servicing the request" exception.

**Decrypting in the NSE**
- This is ordinary NSE use (`mutable-content`). No guideline restricts it.
- The NSE cannot run site JavaScript. Notification text must come from the decrypted payload, for example a Declarative Web Push JSON or a generic notice. Unverified technical point from earlier notes.

**Minimum functionality (4.2)**
- 4.2 is the most frequent rejection reason for webview apps. WebSpace's per-site isolation, proxies and blockers are app functionality beyond a repackaged website.
- Push adds native value.
- 4.2.2 "content aggregators" is the risk to pre-empt in review notes.

**Third-party permission (5.2.2)**
- Apple could ask for permission from displayed third-party services. As a general-purpose browser of user-chosen sites, WebSpace should say it hosts no fixed third-party content.
- This is the same posture as any browser app. It is not verified that Apple treats user-chosen sites as exempt.

**4.7 is probably not the governing clause**
- 4.7 governs mini apps "offered" in the app. WebSpace browses user-chosen sites, which is the 2.5.6 browser case.
- Wording the app as a browser of user-chosen sites, not as offering web apps, keeps 4.7.1 to 4.7.5 out of scope. I did not read 4.7.1 to 4.7.5.

### Gaps
- I did not read guidelines 4.7.1 to 4.7.5; the fetch stopped at 100k of 114k characters and those clauses were not quoted. Nor did I read the Apple Developer Program License Agreement's APNs terms (for example any rule on content of others sent via your APNs certificate).
- I found no precedent app on the App Store that relays arbitrary websites' Web Push through its own APNs. Firefox iOS relays only Mozilla services. I did not research multi-site wrappers (Ferdium-like apps on iOS) or check their push behaviour.
- I found no Apple text on the 4 KB APNs payload limit versus a 4096-byte Web Push record; this is a technical gap from the earlier notes.

## Cross-store summary

| Store | Verdict | Hard blocker | Forms / disclosures |
|---|---|---|---|
| Google Play (`fmain`) | Allowed with conditions | None found | Data safety: Device or other IDs if a project server or FCM SDK sees a token; E2E payloads exempt; listing must not look like webview spam of one site; FGS type declaration only if one is ever used (avoid expedited work on API < 31) |
| F-Droid (`fdroid`) | Allowed | Any Firebase / Play Services library in the flavor | No form. Avoid an on-by-default project server that reports (Tracking); a hosted default should be changeable (Tethered Network Services exemption); NonFreeNet unlikely since ntfy/autopush are free software |
| Apple App Store | Allowed with conditions, highest risk | None found in text; 4.2 rejection risk is practical, not textual | Privacy policy covering the relay (5.1.1(i)); consent before sending endpoints to sites (5.1.2(i)); in-app per-site opt-in/opt-out (4.5.4); nutrition label: Device ID collected for App Functionality; review notes explaining E2E encryption and no payload retention |
