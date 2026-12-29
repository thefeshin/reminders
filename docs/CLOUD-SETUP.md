# Cloud sign-in setup (Google Drive and OneDrive on Android)

On Android, the app can't open Google Drive or OneDrive folders through the system folder picker, so it signs in to
each service itself (see `PLAN-android-windows-cloud.md` §2.1). Each service needs a free app registration, owned by
whoever publishes the app. Client IDs and API keys created here are public identifiers. They go into the app and the
repo; no secrets are involved.

The Android app is identified by its package name and its signing certificate.

| | Value |
|---|---|
| Package name | `me.thefeshin.reminders` |
| Release key SHA-1 | `A1:9F:F4:68:A2:AE:D6:25:89:3C:56:15:02:B7:57:C5:C2:78:82:0B` |
| Release key signature hash (Microsoft) | `oZ/0aKKu1iWJPFYVArdXxcJ4ggs=` |
| Debug key SHA-1 (owner's build machine) | `D4:33:4B:F4:F8:30:CD:C1:72:CF:B3:3E:71:78:9C:DC:4A:1B:D0:68` |
| Debug key signature hash (Microsoft) | `1DNL9PgwzcFyz7M+cXic3Eob0Gg=` |

If you fork the app, use your own package name and keys. Print a key's SHA-1 with
`keytool -list -v -keystore <file> -alias <alias>`. The Microsoft signature hash is that SHA-1's raw bytes in base64:
`echo <SHA1 without colons> | xxd -r -p | base64`.

## Google Drive (Google Cloud)

1. Open <https://console.cloud.google.com/> and create a project, e.g. **Reminders**.
2. **APIs & Services › Library:** enable **Google Drive API** and **Google Picker API**.
3. **Google Auth Platform** (OAuth consent screen):
   - **Branding:** app name *Reminders*, your support email, and a developer contact email.
   - **Audience:** *External*. While the app is in *Testing*, add your own Google account (and any testers) as test users.
   - **Data access:** add the scope `https://www.googleapis.com/auth/drive.file`. It's non-sensitive and only lets the app see files it created or that the user picked.
4. **Clients › Create client › Android:** package `me.thefeshin.reminders` with the **release** SHA-1. Then create a second Android client with the **debug** SHA-1.
5. **Clients › Create client › Web application**, named *Reminders Picker*. Its authorized JavaScript origin is `https://thefeshin.github.io`, where the small "choose an existing folder" page will live.
6. **APIs & Services › Credentials › Create credentials › API key.** Restrict it to the **Google Picker API**, with an HTTP-referrer restriction of `https://thefeshin.github.io/*`.
7. Note down three values for the app: the **project number** (Picker "app ID"), the **web client ID**, and the **API key**.

**Publishing to everyone (later):** switch the audience to *In production* and submit for brand verification. That
needs a home page and a privacy policy on a domain you've verified; GitHub Pages works. Because `drive.file` is
non-sensitive, there's no paid security assessment.

## OneDrive (Microsoft Entra)

1. Open <https://entra.microsoft.com/> and go to **App registrations › New registration**. If your account has no
   directory yet, Microsoft asks you to create one; a free Azure account is enough.
   - **Name:** *Reminders*.
   - **Supported account types:** *Accounts in any organizational directory and personal Microsoft accounts*.
   - Leave the redirect URI empty for now.
2. **Authentication › Add a platform › Android:** package `me.thefeshin.reminders` and the **release** signature hash.
   Then add a second Android entry with the **debug** signature hash.
3. **API permissions › Add › Microsoft Graph › Delegated:** add `Files.ReadWrite` and `offline_access`.
   `User.Read` is there by default.
4. Note down the **Application (client) ID**.

**Work or school accounts:** some organisations require admin consent for third-party apps.
**Publisher verification** (optional, needs a free Microsoft Partner Network ID) removes the "unverified" label on the
consent screen.

## Where the values go

The app reads these from `android/app/src/main/res/values/cloud_config.xml`, which is committed because the IDs are
public: `google_picker_app_id`, `google_web_client_id`, `google_api_key` and `msal_client_id`. The MSAL redirect URI
is derived from the package name and signature hash.
