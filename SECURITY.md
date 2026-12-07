# Security policy

## Reporting a vulnerability

Please **do not open a public issue**. Use GitHub's private reporting instead:
**Security** tab → **Report a vulnerability**. You can write in English or Spanish.

Include the app version, phone and Android version, and the steps to reproduce it.
Stemo is maintained by one person in their free time: expect a first answer within about two weeks.

## Supported versions

Only the latest release receives fixes.

## Most relevant areas

- Decoding of audio files chosen by the user (native C++ code).
- Model downloads: HTTPS, size and SHA-256 verification.
