# Prompt Log

This document records the prompts and key engineering decisions used to build the modifications in this fork of [Postie](https://github.com/igorkulman/Postie).

- **Author / Agent:** Gemini Helium
- **Date:** December 30, 2026
- **Repository:** [`WilCF/Postie`](https://github.com/WilCF/Postie)

## Prompts Used

1. **Feature implementation & release setup**
   > Please augment this app to Show CID (embedded) images as well as Gmail labels. Labels should show as folders/categories do in the gmail web interface, similar to the attached image. Then create a release so that I may download and try it on my own. Ask me any questions you need to. From the original repo: "If you fork Postie, create your own OAuth client in Google Cloud and put it in Configuration/Google.local.xcconfig (see the .example file)." guide me through doing that.

   *Attached:* Screenshot of Gmail's left sidebar showing Categories (`Social`, `Updates`, `Forums`, `Promotions`), nested labels/sublabels, unread counts, and drag-and-drop.

2. **Architecture check: MCP vs. Gmail REST API**
   > would there be any reason to do this with MCP vs. api? create visual way to explain this to me

   *Outcome:* Decided to keep the direct Gmail REST API (no extra server process, lower latency, direct binary handling for CID images, fits existing SQLite sync, and still requires the same Google OAuth client).

3. **Google Cloud API clarification**
   > which api

   *Attached:* Google Cloud API Library search results for `people`.  
   *Outcome:* Selected **Google People API** (not the legacy Contacts API).

4. **Design & release preferences (answers to clarifying questions)**
   - **Label scope:** Read-only sidebar browsing (nested labels, Gmail Categories, and unread counts only).
   - **OAuth client:** Local-only / repository secrets (`GOOGLE_CLIENT_ID` and `GOOGLE_REVERSED_CLIENT_ID`), without embedding a new client in git.
   - **Packaging:** Ad-hoc signed `.dmg` built via GitHub Actions with Sparkle automatic updates disabled so upstream releases don't overwrite the fork.

5. **OAuth consent screen clarification**
   > shouldnt i do internal audience since it is just me?

   *Outcome:* Personal `@gmail.com` accounts must use **External** audience in **Testing** mode with explicit Test users (Google Workspace orgs can use **Internal**).

6. **OAuth scopes clarification**
   > ? same for email

   *Attached:* Google Cloud Console scope dropdown for `profile`.  
   *Outcome:* Selected `openid`, `https://www.googleapis.com/auth/userinfo.profile`, `https://www.googleapis.com/auth/userinfo.email`, plus the required Gmail and Contacts scopes manually.

7. **OAuth client plist**
   Uploaded the iOS OAuth client `.plist` (`BUNDLE_ID: sk.kulman.Postie`). Configured `GOOGLE_CLIENT_ID` and `GOOGLE_REVERSED_CLIENT_ID` as GitHub Actions secrets and wrote a gitignored `Configuration/Google.local.xcconfig`.

8. **CI runner & signing constraints**
   > can we do the arm64 mac os runners locally to get around that delay?
   > lets do b, i dont have xcode installed
   > *(Shared GitHub's security warning about self-hosted runners on public repositories.)*
   > yes github release thats the way to go

   *Outcome:* Avoided attaching a self-hosted runner to a public fork; kept builds on isolated GitHub-hosted macOS runners with a configurable `runner` input (`macos-26` default, `xcode-27` supported).

9. **Documentation & attribution**
   > you should update the readme.md as well with my updates/fixes and the autho as 'gemini helium' and what prompts I used to make the changes (maybe not in readme.md but wherever engineers agree to put prompt engineering in their repos for vibe coding)

## Changes Produced

- **CID (embedded) images** (`Postie/Gmail/InlineImages.swift`, `Postie/Views/HTMLMessageBody.swift`, `Postie/Gmail/GmailModels.swift`, `Postie/Gmail/GmailCache.swift`, `Postie/Gmail/GmailAPI.swift`, `Postie/Models/GmailPresentation.swift`, `Postie/Models/MailModels.swift`, `Postie/Views/ThreadDetailView.swift`)
- **Read-only Gmail labels & categories sidebar** (`Postie/Gmail/GmailLabels.swift`, `Postie/Gmail/GmailAPI.swift`, `Postie/Gmail/GmailReaderStore.swift`, `Postie/Gmail/MailHub.swift`, `Postie/Models/InboxModel.swift`, `Postie/Views/MailComponents.swift`, `Postie/Views/GmailInboxView.swift`, `Postie/Views/ConversationListView.swift`, `Postie/Views/ConversationDetailView.swift`, `Postie/Views/MailCommands.swift`)
- **Fork OAuth override, Keychain fallback, and Sparkle update safety** (`Configuration/Google.xcconfig`, `Configuration/Info.plist`, `Postie/Gmail/AccountVault.swift`)
- **Tests & CI** (`Tests/InlineImageTests.swift`, `Tests/GmailLabelTests.swift`, `Tests/UpdaterTests.swift`, `.github/workflows/build-release.yml`)
