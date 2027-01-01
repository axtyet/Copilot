---
layout: default
lang: en
title: Navo privacy policy
description: "How Navo handles Telegram sessions, messages, AI requests, badges, TON testnet records, translation, permissions, analytics and advertising."
last_modified_at: 2026-12-31
permalink: /privacy.html
nav_order: 4
---

# Navo Privacy Policy

**Last updated:** 31 December 2026

[简体中文](zh-CN/privacy.html)

Navo is an independent, unofficial Telegram client. It is not affiliated with or endorsed by Telegram Messenger Inc. or its affiliates.

This policy explains how Navo processes information on your device, through Telegram, through services operated for Navo, and through other providers. Features and providers may vary by platform, build, region, and your choices.

## 1. Contact Navo

The Navo team is responsible for the Navo-specific processing described in this policy.

Privacy enquiries and requests: **support@navo.im**

Website: **[https://www.navo.im](https://www.navo.im)**

Telegram and the other providers listed below process information under their own terms and privacy policies. They may act as independent controllers or as service providers, depending on the feature.

## 2. Telegram accounts, chats, and on-device data

Navo connects directly to Telegram through TDLib using Telegram API credentials.

- Your phone number, login codes, profile, contacts synced with Telegram, chats, messages, calls, media, and related account data are processed by Telegram to provide its service. See [Telegram's Privacy Policy](https://telegram.org/privacy).
- TDLib databases, downloads, caches, settings, and drafts are normally stored in the app's private storage on your device.
- Navo does not operate a general relay for ordinary Telegram messages and does not routinely send ordinary chat contents to a Navo backend.

There are specific exceptions chosen or triggered by a feature: account-session backups, optional AI features, badge services, location address lookup, content submitted to the resource or advertising services, reports, analytics, and diagnostics. They are described below.

## 3. Account-session backup

Account-session backup is **enabled by default** on supported Android, iOS, macOS, and Windows builds. Its purpose is to help recover an account already authorized on your device.

### What a backup contains

A backup may contain:

- a Telegram/TDLib session credential capable of restoring access to the account;
- the local account and slot identifiers;
- the Telegram user ID, display name, and phone number;
- backup format and creation time.

It does not include the TDLib message database, downloaded media, cache, or application logs. The session credential is sensitive and should be protected like a login credential.

### Where it is stored

| Platform | Storage |
|---|---|
| Android | The app's encrypted secure storage on the device. Android application backup is disabled for this data. |
| iOS | Navo first attempts to save the item in a synchronizable Apple Keychain entry. If iCloud Keychain is enabled, Apple may synchronize it to your other signed-in devices. If synchronizable storage is unavailable, Navo falls back to a local Keychain entry. |
| macOS | Apple Keychain on the Mac; if that operation is unavailable, the app may use a local application file as a best-effort fallback. |
| Windows | A file under the user's local application data, encrypted with Windows Data Protection API (DPAPI) and bound to that Windows user/device context. |

Navo does not upload these backup records to a Navo server. Apple may process a synchronizable iOS Keychain item under [Apple's Privacy Policy](https://www.apple.com/legal/privacy/).

### Your controls and deletion

Open **Settings → Privacy & Security → Account Backup** to review and delete individual backups. Turning account backup off deletes the backups currently known to Navo and prevents new backups while it remains off.

Deleting a backup is **not the same as terminating a Telegram login session**. To revoke a session, use Telegram's logged-in/active devices controls or log that session out. Uninstalling Navo may not remove an Apple Keychain item, an iCloud-synchronized copy, or every platform-created local file. Use the in-app backup controls before uninstalling when you want the backups removed.

Backups have no fixed automatic expiry in the current implementation. They remain until replaced, deleted by you, removed when backup is disabled, or cleared by the relevant operating-system storage service.

## 4. Location and maps

When you select a location or open location details—including a location shared by somebody else—Navo may send the latitude and longitude, rounded to approximately six decimal places, to the OpenStreetMap Foundation's **Nominatim** service to convert coordinates into a readable address. Nominatim may also receive ordinary network information such as your IP address, request time, user agent, and device/browser or operating-system information. See the [OpenStreetMap Foundation Privacy Policy](https://osmfoundation.org/wiki/Privacy_Policy).

On supported non-iOS platforms, map tiles may also be loaded from OpenStreetMap. iOS may use Apple Maps to render the map, but the Nominatim address request can still occur.

If you choose to send or live-share a location in a chat, the location is also transmitted through Telegram. Background/continuous location permission, where requested, is used for an active live-location feature rather than ordinary map viewing. Denying location prevents current/live-location features but does not prevent you from viewing a manually supplied location.

## 5. Navo-operated resources, advertisements, and reporting services

Some optional discovery, owner, advertising, safety, and support features communicate with services used by Navo. These services are currently hosted using Supabase. Data may include:

| Function | Information processed | Purpose and visibility |
|---|---|---|
| Device registration and service security | A generated device/client identifier and secret, device fingerprint, platform, app version, IP-derived/network information, first-seen and last-seen times, status, and security/audit records | Authenticate the client, protect the service, prevent abuse, and troubleshoot access. Not intended for public display. |
| Resource Plaza submissions and owner binding | Telegram user ID, username/display name, Telegram chat ID, title, username, category, description, invite link, ownership/login information, review status and moderator notes | Review, publish, attribute, and manage submitted resources. Approved listing details and invite links are public. |
| Resource activity | Resource IDs, open/view/join/install events, device/client identifiers, timestamps, and related request metadata | Operate rankings, measure use, limit abuse, and improve the directory. |
| Owner-created advertisements | Owner Telegram user ID, target chat ID, title, text, media, call-to-action label and URL, placement, status, and report count | Create, review, deliver, and manage advertisements. Approved creative, links, and media may be public to Navo users. |
| Reports | Creative/resource identifiers, reporter or device identifier, selected reason, free-text report content, and timestamps | Review abuse, hide or remove content, and maintain safety records. The reported owner may learn the nature of a report, but Navo does not intentionally publish the reporter's identifier. |
| Support communications | Your email or Telegram details and whatever text, attachments, logs, or account identifiers you choose to provide | Respond to the request, investigate a problem, and protect the service. |

Advertising media may be uploaded to a publicly retrievable Supabase storage URL so it can be displayed. Deleting an advertisement record may not by itself remove every previously uploaded or cached media object. Contact **support@navo.im** to request removal of associated files or other backend records when an in-app delete control is unavailable.

Supabase and its infrastructure providers may process these records outside your country. The particular primary database region is selected in Navo's Supabase project configuration and may change with deployment. See [Supabase's Privacy Policy](https://supabase.com/privacy) and [region documentation](https://supabase.com/docs/guides/platform/regions).

## 6. Advertising

The advertisements you see are not all provided by the same party.

### Google advertisements

When enabled for a particular Android or iOS build/region, Google AdMob may display:

- native advertisements in eligible public channel conversations;
- banners in eligible high-traffic bot chats, which can be private bot conversations;
- interstitial advertisements around eligible long-video playback or media albums.

Google's Mobile Ads SDK, consent tools, and advertising partners may process IP address, device and app information, advertising or app-instance identifiers, consent choices, approximate location inferred from network information, and advertisement impressions/interactions for delivery, frequency control, fraud prevention, personalization where permitted, and measurement. See [Google's Privacy Policy](https://policies.google.com/privacy), [advertising information](https://policies.google.com/technologies/ads), and [partner-site data explanation](https://policies.google.com/technologies/partner-sites).

On iOS, Navo requests App Tracking Transparency permission before accessing data for cross-app tracking where required. Refusing tracking does not remove all advertisements; it restricts access to the advertising identifier and personalized tracking. Regional consent choices are presented through Google's consent tools where required. You can also manage advertising choices in the device's privacy/advertising settings.

### Telegram official sponsored content

Telegram may provide official sponsored messages or monetization information through its service in supported contexts. Where such content is displayed, Telegram controls the relevant Telegram-side processing under its own policy. It is separate from Google advertisements and owner-created Navo advertisements.

### Owner-created Navo advertisements

Eligible channel, group, or bot chats may contain advertisements created by resource owners for banner, feed, interstitial, or bottom placements. Their content, links, and uploaded media are stored by the Navo services described in Section 5. These are not Google or Telegram advertisements. Opening a link or sending pre-filled text is your choice and may reveal information to the destination or chat recipient.

Some builds or regions disable one or more advertising systems. This does not change the disclosures for builds where they are enabled.

## 7. Analytics and diagnostics

Availability depends on build configuration. These services are not described as "anonymous": pseudonymous identifiers and technical information can still be personal data.

| Provider | Information and purpose |
|---|---|
| Firebase Analytics | May receive an app-instance identifier, app-open and screen/navigation events, selected feature events, app display/version/build and source revision, device/app information, approximate location derived by the provider, and interaction statistics. Navo uses it to understand reliability, adoption, and feature use. See [Firebase Privacy and Security](https://firebase.google.com/support/privacy) and [Google's Privacy Policy](https://policies.google.com/privacy). |
| Sentry | May receive errors, crashes, stack traces, hang or memory-growth diagnostics, breadcrumbs, app version/build/channel, runtime, operating-system, and device information needed to diagnose faults. Navo configures `sendDefaultPii` as false and Dart transaction tracing sampling as zero, but those settings do not mean that an error event contains no personal or identifying technical information. See [Sentry's Privacy Policy](https://sentry.io/privacy/). |

SDK retention is controlled by the applicable Navo project settings and provider terms. Navo does not promise a universal fixed retention period for these records.

### Website visits and download clicks

We use Supabase to count page views and the first download link clicked per page load. The aggregate table contains only UTC day, page category, page language, country code when available, event type and count. This counter sets no cookies, creates no visitor ID and stores no IP addresses, full URLs or messages in the table. The service provider may receive ordinary network request data when processing requests. The website skips this counter when the browser signals Do Not Track or Global Privacy Control. Clicks do not confirm installation.

### Google services on the website

Public pages also load Google Tag Manager for website analytics and Google AdSense for advertising. Google Analytics may collect page addresses, referral sources, browser and device information, and interactions with the site. The cookie and tracking preferences described above for the Supabase counter apply only to that counter.

Google and other advertising providers may use cookies or similar identifiers to measure ads and personalize them based on visits to this and other sites, depending on your settings and consent. See [how Google uses information from partner sites](https://policies.google.com/technologies/partner-sites). You can turn off personalized Google ads in [My Ad Center](https://myadcenter.google.com/) and manage cookies in your browser.

## 8. Optional AI features and badges

### When you use an assistant

Check the model and provider shown for the task you are using. In builds with the integrated assistant you can sign in to a supported service, enter your own API key or choose a custom endpoint. Telegram features have separate model settings. Earlier configurations may refer to [Ollama](https://ollama.com/privacy) or [NVIDIA](https://www.nvidia.com/en-us/about-nvidia/privacy-policy/). A version number alone does not identify the recipient.

Opening the separate assistant from a chat does not automatically attach the conversation or your unfinished message. When you submit a request, the selected service may receive your instructions, applicable conversation context, enabled memories, attachments, images or audio. Choosing a cloud speech service, web search, a connected tool or an external workspace can send relevant audio, queries, files or tool arguments to that service. Check tool permissions and any requested folder access. Disable unused connections and revoke access with the provider where necessary.

For chat summaries, briefings, analysis or drafting, the model may receive selected or recent message excerpts, a chat title, time range and instructions. Check the [Telegram API terms](https://core.telegram.org/api/terms) before using these tools. Do not submit other people’s messages unless an exception applies. Each person concerned must knowingly and explicitly agree to that particular use and continue to agree. Permission for one chat does not extend to others. Verifying a device does not provide this consent. See [Telegram’s content licensing terms](https://telegram.org/tos/content-licensing). Even if speakers are labeled with aliases, text can contain identifying information.

Suggestions can make a request before you send a reply. Where enabled, automatic model replies can process incoming content and send a message without a separate review each time. Fixed replies use your saved text without a model request. In the integrated version, the device coordination service uses the verified account, device credentials, event and scope identifiers, action and version to coordinate sending. That request does not include the chat text or your model key. Select manual mode in the chat to stop automatic sending. Review model requests, translation and scheduled tasks separately.

### History, memory and backups

Navo can keep conversations, notes, results, request counts and settings locally. Title generation and memory organization can call a model. A temporary chat is discarded when you leave it and cannot write new memories, but can read enabled memories. Diagnostic logs, if enabled, can contain private content. Review history, memory and log settings separately. If you export or back up data, protect the file and check your chosen storage provider. Assistant backups and Telegram AI records have separate controls from the account session backups in Section 3.

Pausing requests or deleting a local conversation cannot withdraw data already sent. Provider policies govern their own retention, deletion and use of inputs, including possible use for training. Remove copies you control and contact the relevant provider about data held there.

### Badge artwork, drafts and visibility

The badge service uses your Telegram identity to associate drafts, issued works, claims, invitations and display choices with your account across Navo, the badge website and the Mini App. In the photo editor the original, mask and repair strokes stay on the editing device. Confirming a cutout uploads the finished image. When you keep the background, the finished image including that background is uploaded when you confirm issuance. Check faces and identifying details in the preview. Generating an image in the assistant is a separate request to the selected provider.

Synced badge drafts are encrypted in storage. The service can decrypt them to list and restore your work. Each successful save renews the draft and its still-valid private assets for seven days. Expiry limits access and is separate from the timing of storage cleanup. Issued artwork, claim records and public copies have different lifetimes.

Listed works and the public profile details you provide can appear in the gallery. You choose which items appear in your showcase. People with a work or numbered-card link may see it and share it. Limit claim eligibility separately. Removing a listing cannot recall copies others saved.

### Optional TON testnet activity

Ordinary badge claims require no wallet. For testnet features the service can associate your verified account with a wallet address, ownership proofs, item numbers, orders, invitations and transaction status. When you choose a Telegram contact in the transfer flow, the service receives the selected recipient rather than your full contact list. Accepting a transfer invitation can disclose the receiving address to the sender.

The wallet and network process approvals and transactions. On-chain addresses, items and transfer history may be visible to others. A transfer can change the current holder while leaving the original claim in place. Unlinking a wallet or removing a display cannot erase previously disclosed addresses or submitted blockchain records. Use available account controls or contact us about service records you want removed.

## 9. Permissions and your choices

Navo asks the operating system for a permission only where the installed platform and a related feature require it. Not every permission appears on every platform.

| Permission | When and why it is used | Effect of refusing |
|---|---|---|
| Camera | Capture media, video calls, and scan a Telegram login QR code | Those capture/call/scan actions are unavailable; existing chats still work. |
| Microphone | Voice messages and voice/video calls | Audio recording or call microphone is unavailable. |
| Photos/media library | Select and save images, videos, and other media | Library import/save is limited; files available through another picker may still work. |
| Location while using the app | Select current location, nearby/map functions, and start location sharing | Current-location features are unavailable; manual map viewing may remain available. |
| Background/continuous location | Continue a live-location session you deliberately started | Live updates stop or work only while Navo is foregrounded. |
| Notifications | Message, call, and service alerts | Navo will not show the denied notification types. |
| Calendar | Add an event you choose from a message or feature | Navo cannot create that calendar event. |
| Reminders | Add a reminder you choose | Navo cannot create that reminder. |
| Screen recording (macOS) | Share or capture your screen during a supported call | Screen sharing/capture is unavailable. |
| Tracking/advertising identifier (iOS) | Cross-app advertisement measurement or personalization where enabled and allowed | Tracking is restricted; non-personalized/contextual ads may still appear. |

You can withdraw a permission at any time in your operating system's settings. Previously sent information is not automatically deleted by withdrawing permission; use the deletion controls described in this policy as well.

Navo accesses Telegram contacts through your Telegram account. It does not require the operating system's address-book permission for that Telegram contact list.

## 10. Other network services

- If you select an optional Google Font in Appearance settings, the font may be downloaded from Google. Google receives ordinary request and network information. Default system fonts do not require this download.
- Desktop and sideload builds may contact Navo's hosted update feed to check the current version. The host receives ordinary request information such as IP address and user agent.
- Push notifications may involve Telegram and the platform push provider (Apple Push Notification service or Google's Firebase Cloud Messaging). A platform push token is registered as needed for delivery; the providers process it under their policies.
- The Navo website and release files may be hosted on GitHub Pages/GitHub. GitHub may receive ordinary web request information. See [GitHub's Privacy Statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).

## 11. Retention and deletion

Retention depends on the type of information:

- **Telegram data:** retained and deleted by Telegram under its policy and your Telegram settings. Deleting Navo or a Navo backup does not delete your Telegram account.
- **Badge drafts and public records** are described in Section 8.
- **Local application data:** remains until removed by an in-app control, cleared through operating-system settings, or deleted with the application, subject to the Keychain/secure-storage exceptions in Section 3.
- **Session backups:** no fixed automatic expiry; see Section 3 for deletion controls.
- **Navo backend records:** retained while a listing, owner relationship, advertisement, report, or security record is active or as needed to operate, moderate, secure, and document the service. Use available owner controls or contact us for deletion. There is no single fixed retention period for all categories.
- **Public content and media:** may remain available until removed. Copies can remain temporarily in caches, and third parties may have copied public material.
- **Analytics and diagnostics:** retained according to Navo's current provider/project configuration and the providers' applicable terms.
- **Support records:** retained as needed to answer the request, document the response, prevent abuse, and meet legal obligations.

We may preserve limited information where reasonably necessary for fraud/security, disputes, legal claims, accounting, or a binding legal obligation, and may retain de-identified or aggregated information that no longer identifies you.

To delete the Telegram account itself, use **Settings → Privacy & Security → Delete Telegram Account** in Navo if available, or Telegram's official app/site. To delete Navo-specific backend information, email **support@navo.im** with enough information for us to locate and verify the record. Do not email login codes or session credentials.

## 12. International processing

Navo uses providers with infrastructure in multiple countries. Information sent to Telegram, Supabase, Google, Apple, Sentry, OpenStreetMap, wallet or network services, Ollama, NVIDIA, GitHub, or a provider you configure may be processed outside your country. The applicable provider safeguards and privacy policy govern that processing. Exact locations can vary with the selected project region, routing, redundancy, and the provider's subprocessors.

## 13. Your privacy rights

Depending on your location, you may have rights to request access, correction, deletion, portability, restriction or objection, and to withdraw consent. You may also have the right to complain to a privacy regulator. These rights can be subject to identity verification and legal exceptions.

For Telegram-held data, use Telegram's controls or contact Telegram. For Navo-specific backend, advertising, report, or support data, contact **support@navo.im**. Include the relevant Telegram user ID, resource/advertisement identifier, or other non-secret detail needed to find the record. Never send a login code or session credential.

## 14. Children

Navo is not directed to children under 13 or below the minimum age required to use Telegram or consent to data processing in their jurisdiction. If you believe a child has provided Navo-specific personal information contrary to applicable law, contact us.

## 15. Security

Navo uses operating-system storage protections and HTTPS for the network services described above where supported. No storage or transmission method is completely secure. Keep your device locked, protect Telegram's two-step verification, review active sessions, and treat session backups and exported logs as sensitive.

## 16. Changes

We may update this policy as features, providers, or legal requirements change. We will update the date above and, where required, provide an additional notice or request consent before materially different processing begins.

[Terms of Service](terms.html) · [Home]({{ site.baseurl }}/)
