# PCSN Replay (iOS v1)

Native SwiftUI iPhone app for **Poison Croquet® Sports Network (PCSN)** replay tracking, on-device video processing, shot-by-shot analysis, and broadcast prep—with zero server required.

## What's Inside v1
- **Multi-Game Tracker:** Track multiple ongoing or finished games with per-game player ↔ ball color mappings (in official turn order: Blue, Red, Black, Yellow, Green, Orange), next wickets, dead balls, poison status, and missing turns.
- **100% On-Device Video Processing (`OnDeviceVideoProcessor.swift`):** Native Swift port of `croquet_replay-v2.py` using `AVFoundation` hardware decode + `Accelerate` vDSP:
  - 16 kHz mono audio strike & 195 Hz 5-bin DFT chime detector (10 ms hop for close double-chimes) → `sounds.csv`
  - 32-frame `overview.jpg` + automatic usable gameplay window detection
  - Automatic overhead course-map peek detection → high-res `map_NN.jpg`
  - 10 fps `closeup_NN.jpg` contact sheets (auto-switching lawn/map crops)
  - On-demand 20 fps `--at` zoom strips for any timestamp or sound event
- **Poison Croquet Rules Engine (`PoisonCroquetRules.swift`):** Deterministic shots-left math checker that flags mismatches as `CHECK` and automatically updates the game's running state.
- **Full Details + PCSN Broadcast Prep:**
  - **Direct Vision AI (Gemini or Claude):** Sends only the tiny on-device JPEGs (~1–3 MB) to get a shot-by-shot timed log, ranked highlights, ~80-word HeyGen copy boxes (with `Mike V.R.` / `Dyno Valley` / `Victor` fixes + locked-off stillness prompt), and a 30-second edit beat sheet.
  - **On-Device Only Mode:** Copy the pre-filled chat packet prompt + contact sheets to any AI chat without needing an API key.

## Run on Your iPhone
1. Open `PCSNReplay.xcodeproj` in Xcode.
2. Select the **PCSNReplay** target → **Signing & Capabilities** → pick your Apple Developer Team.
3. Connect your iPhone and press **Run (⌘R)**.
4. (Optional) Open **Settings** (gear icon) in the app to add a Gemini or Anthropic API key, or leave it on **On-Device Only**.
