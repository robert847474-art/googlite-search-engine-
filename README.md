# GooglLite

GooglLite is a small Windows search app with Google-colour styling, web suggestions, instant answer-style web results, and OpenAI-powered answer/suggestion support.

## Run

Double-click `GooglLite.cmd`, or use the Start Menu/Desktop shortcut after installation.

## Install Shortcuts

Run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-GooglLite.ps1
```

## AI

The app reads `OPENAI_API_KEY` from the process environment or from `.env.local` in the workspace parent folder. The key is not displayed by the app.

