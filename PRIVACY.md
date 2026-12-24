# Privacy Policy — Savun Terminal

Savun Terminal (project `terminal`, Android package `ru.savun.firewall_terminal`) is a local SSH client for working with remote servers, a terminal, and SFTP.

This document combines the Privacy Policy, Privacy Notice, and Data Subject Rights.

## 1. Data We Process

The app processes only the data needed for its features:

- SSH server profiles: name, address, port, username, authentication type, and ProxyJump settings;
- passwords, private SSH keys, and their passphrases, if the user saves them in the app;
- host key fingerprints for verifying the server on subsequent connections;
- files selected by the user for import, upload to a server, or download through SFTP;
- voice commands, if the user enables voice input.

The app does not require an account and does not include its own analytics or advertising SDKs.

## 2. Purposes and Storage

| Data category | Purpose | Where it is stored |
|---|---|---|
| SSH server profiles | Connecting to selected servers | Local SQLite database `vpngate.db` |
| Passwords and SSH keys | Authentication on the remote server | Secure storage on Android/iOS; `app_storage.json` on macOS and in the desktop fallback |
| Host key fingerprints | Verifying server identity | Local settings |
| Files selected by the user | SFTP upload/download and file opening | The device and the remote server selected by the user |
| Voice commands | Entering a command as text | Processed by the system speech recognizer; the app does not save audio recordings |

On Android and iOS, passwords, keys, and passphrases use platform secure storage through `flutter_secure_storage`.

On macOS and in the desktop fallback, secrets are stored in the plain JSON file `app_storage.json` in Application Support. The app does not encrypt this file; the user must protect access to it.

## 3. How Data Is Transferred

Data is transferred only in scenarios selected by the user:

- an SSH connection is established with the server address specified by the user;
- SFTP uploads or downloads only files selected by the user;
- a voice command is processed by the system speech recognizer;
- opened HTTP/HTTPS links are passed to the browser selected by the user;
- downloaded files are opened through the external application selected by the user.

The app does not sell personal data or transfer it to its own analytics service.

## 4. Device Permissions

| Permission | Purpose |
|---|---|
| `INTERNET` | SSH, SFTP, Mosh, and SSH tunnels |
| `RECORD_AUDIO` | Voice input for SSH commands; the microphone is used only after explicit user action |
| `READ_EXTERNAL_STORAGE` | User-selected files and key import on Android versions where this permission applies |
| `READ_MEDIA_DOCUMENT` | Access to documents on newer Android versions |
| `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_MEDIA_AUDIO` | Opening downloaded files of selected types through `open_filex`; the app does not provide gallery browsing as a separate feature |
| `USE_BIOMETRIC` | Optional app lock |
| `WAKE_LOCK`, `FOREGROUND_SERVICE` | Support for background SSH sessions on Android |

Microphone and file permissions are requested only when the corresponding features are used.

## 5. Data Subject Rights

Under applicable personal data laws, the user may exercise the following rights:

- obtain information about processed data;
- request correction of inaccurate data;
- request deletion of data;
- withdraw consent if processing is based on consent;
- file a complaint with the authorized personal data protection authority.

### How to Exercise Your Rights in the App

- A server profile can be deleted from the main screen using the card menu.
- An SSH key can be deleted in the **SSH Keys** section.
- To delete all local data, clear app data in the device settings or uninstall the app.
- On macOS and in the desktop fallback, local settings and secrets are stored in `app_storage.json` in Application Support. The file can be deleted manually after confirming that no required backups exist.

## 6. Contacting the Developer

For requests related to personal data, use the developer contacts listed on the app's RuStore page.

Include the following in your request:

- app version;
- device model and OS version;
- description of the request;
- your preferred contact method.

Do not include passwords, private keys, passphrases, or SSH session contents in your request.

A response will be provided within the timeframes required by applicable law.

## 7. Changes to This Document

New versions of this document will be published in this repository. Material changes will be reflected in the document version.
