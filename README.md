# GooglLite

GooglLite is a small Windows AI search app with Google-colour styling, local customer sign up/login, customer customization, and OpenAI-powered suggested answers.

## Run

Double-click `GooglLite.cmd`, or use the Start Menu/Desktop shortcut after installation.

## Install Shortcuts

Run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-GooglLite.ps1
```

## AI

The app reads `OPENAI_API_KEY` from the process environment or from `.env.local` in the workspace parent folder. The key is not displayed by the app.

## Customer Accounts

Accounts are local to this PC. GooglLite stores customer records and customization preferences under `%APPDATA%\GooglLite\customers.json` using salted password hashes.
