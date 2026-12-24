# MobileCore Upgrade v0.2 — QA & Readiness Report

Date: 2026-12-23
Environment: macOS Apple M1 Max (10 cores, 32 GB RAM), OpenJDK 17, Android SDK (API 34/35/36, NDK `28.2.13676358`, CMake `3.22.1`), Xcode 27.2 (`iOS 27.1` Simulator).
Physical devices connected during this run: **none**.

> [!IMPORTANT]
> **Physical-device boundary:** All runtime tests below were executed on **Host JVM / Python unit tests**, **Android Emulator (`openbot_api35`, `sdk_gphone64_arm64`, API 35)**, or **iOS Simulator (`iPhone Duo`, `6160AE0A-B08A-4A29-B9F5-0F7839BAC46C`, `iOS 27.1`)**. Zero physical-device performance, thermal, battery, Vulkan GPU, KleidiAI, or Metal hardware claims are made.

---

## 1. Honest Verification Matrix

| Layer / Feature | Unit / Host | Android Emulator (`openbot_api35`, API 35) | iOS Simulator (`iPhone Duo`, iOS 27.1) | Physical Device (`Redmi Note 8` / `HONOR ELP-AN00` / `iPhone 11`) |
| --- | --- | --- | --- | --- |
| `llama.cpp` upgraded to `2ed8d0971bdc` (`mtmd` + grammar + embeddings) | **PASS** (Android NDK build `libmobilecore_llama.so` 9.2 MB; iOS `162/162` static libs) | **PASS** (APK installs & launches, native `.so` loads) | **PASS** (`SmolLM2-135M-Instruct-Q4_K_M` + `bge-small-en-v1.5-q8_0` live inference) | **PENDING** (not connected) |
| Android KleidiAI / Vulkan CMake & probe | **PASS** (offline fallback cleanly reports `accelerator="cpu"`, `kleidiAiCompiled=false`, `vulkanCompiled=false`) | **PASS** (`/health` & UI show `CPU`) | N/A | **PENDING** (Vulkan hardware probe requires phone GPU) |
| iOS Metal / Accelerate CMake & build | **PASS** (`iphoneos` unsigned build succeeded; `iphonesimulator` arm64 succeeded) | N/A | **PASS** (`accelerator="accelerate"`, `gpu_layers=0` on Simulator; `metal_available=true`) | **PENDING** (Metal `n_gpu_layers=99` requires signed iPhone 11) |
| `GET /health` Protocol v2 (`mobilecore.local`, major `2`) | **PASS** (`HealthV2AndVlmRerankTest` 3/3) | **PASS** (`HTTP 200`, `accelerator="cpu"`, `vlm_rerank_enabled=false`, `capabilities.*=false` when unloaded) | **PASS** (`HTTP 200`, `protocol_version=2`, `service_id="mobilecore.local"`) | **PENDING** |
| Bearer Auth (`127.0.0.1:8080`, `401` fail-closed) | **PASS** | **PASS** (`/v1/models` `401` no auth / `200` auth; `/v1/embeddings` `401` no auth) | **PASS** (`/v1/models` `401` no auth / `200` auth) | **PENDING** |
| `POST /v1/embeddings` | **PASS** (`OpenAiEmbeddingsHandlerTest` 3/3) | **PASS** (unloaded fail-closed `HTTP 503`; live vector inference untested on Emulator — no GGUF loaded) | **PASS** (`bge-small-en-v1.5-q8_0`, batch 2, 384-dim, L2 norm `1.000000`) | **PENDING** |
| `POST /v1/chat/completions` (`response_format` GBNF/JSON) | **PASS** (`OpenAiToolsAndGrammarTest` 6/6) | **PASS** (`HTTP 200`, `grammar_constrained=true`, `accelerator="cpu"`, stub reply because unloaded) | **PASS** (`json_object` `5.89 tok/s`; `json_schema` exact `{"count": 1, "status": "ok"}`) | **PENDING** |
| `POST /v1/chat/completions` (`tools` / `tool_choice`) | **PASS** (JVM 6/6; ICU regex fix applied at `OpenAiToolsAndGrammar.kt:70-71`) | **PASS (post-fix APK `394ee4fc...`)** — `tool_choice: auto` (`HTTP 200`, `finish_reason: "tool_calls"`, `grammar_constrained: false`) and `tool_choice: required` (`HTTP 200`, `finish_reason: "tool_calls"`, `grammar_constrained: true`); zero `PatternSyntaxException` (stub reply because unloaded) | **PASS** (`tool_choice: required` GBNF-constrained JSON tool object, `5.69 tok/s`) | **PENDING** |
| SSE Streaming (`stream: true`) | **PASS** (`OpenAiSseEncoderTest` 1/1) | Not re-run on unloaded Emulator | **PASS** (token-by-token SSE ending in `data: [DONE]`, `4.07 tok/s`, TTFT `1053 ms`) | **PENDING** |
| Default model switch & persistence | **PASS** (`ModelManagerTest` 5/5) | **PASS** (UI button `切换默认模型` rendered) | **PASS** (`UserDefaults` + UI) | **PENDING** |
| Safe delete confirmation & path-traversal guard | **PASS** (`ModelManagerTest` + `ModelLifecyclePresenterTest` 5/5) | Not triggered on empty Emulator | **PASS** (`/etc/passwd` traversal rejected `HTTP 400`) | **PENDING** |
| 1-click Copy API Config | **PASS** (`HomeScreenPresenterTest` 4/4) | **PASS** (UI buttons `复制 API 配置` on Home & `复制配置` on Developer API rendered) | **PASS** (`UIPasteboard`) | **PENDING** |
| `mobile-model-playground` catalog v1 sync | **PASS** (79/79 unit tests; 24 → 31 models; byte-identical `catalog-v1.json`) | Bundled asset present | N/A | **PENDING** (real-device download/verify) |
| `mobilecode` `feat/mobilecore-v2-upgrade` (PR #46 local integration) | **PARTIAL** (static/contract assertions PASS; **Flutter/Dart SDK not installed**, Dart runtime tests pending) | Not run (requires Flutter APK build) | Not run | **PENDING** |
| `scripts/run_mobilecore_dual_app_qa.py` v2 protocol checks | **PASS** (`20/20` unit tests in `test_run_mobilecore_dual_app_qa.py`) | Ready | N/A | **PENDING** (`--require-physical-device`) |

---

## 2. Live Android Emulator Smoke Details (`openbot_api35`)

- **Device**: `emulator-5554`, `sdk_gphone64_arm64`, API `35`, `ro.kernel.qemu=1` (explicitly **Android Emulator**, never claimed as physical device).
- **APK (initial smoke)**: `/Volumes/SanDisk/Builds/mobilecore/android-app/app/build/outputs/apk/debug/app-debug.apk` (`45 MB`, SHA-256 `a5a0516b0214641852e9ee84511bb7f9615560fa16ccdeec0868d2b12a14f97a`; cold launch `TotalTime: 12834 ms`).
- **APK (post-fix re-smoke, includes #28 ICU regex + #29 duplicate `llama_sampler_accept`)**: SHA-256 `394ee4fc577da75d1e146c7939cbffaeeb78eea73df1613a6b46b4ceb03bfcc2`; cold launch `TotalTime: 2078 ms`.
- **Evidence folders**: `/Volumes/SanDisk/Builds/mobilecore-qa-runs/emulator-smoke/` (initial) and `/Volumes/SanDisk/Builds/mobilecore-qa-runs/emulator-smoke-v2/` (post-fix).
- **Endpoints via `adb forward tcp:18080 tcp:8080`**:
  - `GET /health` → `HTTP 200` (`status: "ok"`, `protocol.name: "mobilecore.local"`, `major: 2`, `minor: 0`, `accelerator: "cpu"`, `vlm_rerank_enabled: false`, `capabilities.*: false`).
  - `GET /v1/models` (no auth) → `HTTP 401` `{"error":{"message":"unauthorized"}}`.
  - `GET /v1/models` (`Bearer local`) → `HTTP 200` (`local-model`, `loaded: false`).
  - `GET /metrics` (`Bearer local`) → `HTTP 200` (`backend: "android-llama-cpp"`).
  - `POST /v1/embeddings` (no auth) → `HTTP 401`.
  - `POST /v1/embeddings` (`Bearer local`, unloaded) → `HTTP 503` (`model_load_failed`: no model loaded).
  - `POST /v1/chat/completions` (`response_format: json_object`, `Bearer local`, unloaded) → `HTTP 200` (`mobilecore.accelerator: "cpu"`, `mobilecore.grammar_constrained: true`, native stub response because no model is loaded).
  - `POST /v1/chat/completions` (`tools` + `tool_choice: auto|required`, `Bearer local`, unloaded) → initial APK (`a5a0516b...`) returned `HTTP 400` (`PatternSyntaxException`); **post-fix APK (`394ee4fc...`) returned `HTTP 200` for both `auto` (`grammar_constrained: false`) and `required` (`grammar_constrained: true`), `finish_reason: "tool_calls"`, `tool_calls[0].function.name: "qa_ping"`, zero logcat errors** (stub payload because unloaded).
- **Emulator cleanup**: `adb forward --remove tcp:18080` and `adb emu kill` succeeded cleanly.

### Screenshots (Android Emulator, full window)

- `android-emulator-home.png` (local artifact, not committed) — Home screen showing `arm64-v8a · CPU`, `✓ Tools / ✓ JSON / ✓ Embed / Vision / Audio`, `复制 API 配置`, and `切换默认模型`.
- `android-emulator-api.png` (local artifact, not committed) — Developer API screen showing `http://127.0.0.1:8080/v1`, `CPU` badge, capability chips, and `复制配置`.

### Findings

1. **[FIXED & RE-VERIFIED on Emulator API 35] Android ICU `PatternSyntaxException` in `OpenAiToolsAndGrammar.kt:313`**:
   Desktop OpenJDK allowed unescaped `}` in `Regex("<tool_call>\\s*(\\{.*?})\\s*</tool_call>")`, whereas Android API 35 ICU threw `PatternSyntaxException`. `@android-api` fixed it at lines 70–71 by escaping `\\}` and pre-compiling `TOOL_CALL_TAG_REGEX`. Re-verified on rebuilt APK `394ee4fc...`: both `tool_choice: "auto"` and `tool_choice: "required"` returned `HTTP 200` with `finish_reason: "tool_calls"` and zero logcat errors.
2. **[Informational] Stale `llama_cpp_revision` in `/health`**:
   Live `/health` reported `"llama_cpp_revision": "e1af89a6815737a5db132eee23a94a8ee58553e0"` (pinned in `OmniArtifactManifest.kt:78` alongside the Omni manifest), while `third_party/llama.cpp` is now upgraded to `2ed8d0971bdc7b488dd58d21fd6ce1a0dc2b5737`.
3. **[UI polish note] Developer API screen route label truncation**:
   On `1080×2400` Emulator screenshot, endpoint rows slightly clip `/v1/chat/` and `/v1/benchmark/` between the HTTP method chip and Chinese description.
4. **[UI honesty note] Static capability badges while unloaded**:
   Home and Developer API screens display `✓ Tools`, `✓ JSON`, `✓ Embed` statically (reflecting runtime support) while `/health` honestly returns `false` until a model is loaded.

---

## 3. QA Runner Upgrade (`scripts/run_mobilecore_dual_app_qa.py`)

Updated on local branch `feat/mobilecore-v2-upgrade` in `/Volumes/SanDisk/Builds/mobilecode/scripts/`:
- Preserved 100% of existing P0 physical-device gates (`--require-physical-device`, 30 airplane-mode tasks, `--require-model-switch`, `--require-background-recovery`, `--require-thermal` with `>= 900s`).
- Added privacy-safe P1/P2 Protocol v2 checks (`exercise_protocol_v2_checks()`, `parse_accelerator_telemetry()`, `validate_embeddings_response()`, `validate_response_format_json_response()`, `validate_tools_response()`), writing `protocol_v2_summary.json` and `manifest.protocol_v2` without persisting raw prompts, completions, embedding vectors, credentials, or host paths.
- Added optional CLI gates: `--require-protocol-v2`, `--require-embeddings`, `--require-tools`, `--require-response-format`.
- Verification: `python3 scripts/test_run_mobilecore_dual_app_qa.py -v` → **20/20 tests OK (0.047s)**.

---

## 4. Physical-Device Readiness Runbook (Not Executed Yet)

### A. Android — Redmi Note 8 (baseline low-RAM / CPU) & HONOR ELP-AN00 (flagship / Vulkan candidate)

Prerequisites:
1. Build MobileCore debug/release APK + MobileCode pure-debug APK & androidTest APK (requires Flutter SDK on host).
2. Provision **two** SHA-256-verified GGUF models on device (for `--require-model-switch`), e.g. `qwen2.5-0.5b-instruct-q4_k_m.gguf` and a second model (`bge-small-en-v1.5-q8_0.gguf` or `qwen3-0.6b-q4_k_m.gguf`).
3. Collect exact APK signer SHA-256 fingerprints with `apksigner verify --verbose --print-certs`.

```bash
export HOME=/Users/mac
export ANDROID_HOME="$HOME/Library/Android/sdk"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/build-tools/35.0.0:$PATH"

# Replace <SERIAL> with adb devices ID (Redmi Note 8 or HONOR ELP-AN00)
SERIAL=<SERIAL>
OUT=/Volumes/SanDisk/Builds/mobilecore-qa-runs/physical-${SERIAL}-$(date -u +%Y%m%dT%H%M%SZ)

python3 /Volumes/SanDisk/Builds/mobilecode/scripts/run_mobilecore_dual_app_qa.py \
  --serial "$SERIAL" \
  --mobilecore-apk /Volumes/SanDisk/Builds/mobilecore/android-app/app/build/outputs/apk/debug/app-debug.apk \
  --mobilecode-apk /Volumes/SanDisk/Builds/mobilecode/mobile_agent/build/app/outputs/flutter-apk/app-pure-debug.apk \
  --mobilecode-test-apk /Volumes/SanDisk/Builds/mobilecode/mobile_agent/build/app/outputs/apk/androidTest/pure/debug/app-pure-debug-androidTest.apk \
  --expected-mobilecore-cert-sha256 <MOBILECORE_CERT_SHA256> \
  --expected-mobilecode-cert-sha256 <MOBILECODE_CERT_SHA256> \
  --expected-mobilecode-test-cert-sha256 <MOBILECODE_TEST_CERT_SHA256> \
  --require-physical-device \
  --require-model-switch \
  --require-background-recovery \
  --require-thermal \
  --thermal-duration-seconds 900 \
  --require-protocol-v2 \
  --output-dir "$OUT"
```

Expected checks on hardware:
- **Redmi Note 8**: confirm safe CPU fallback (`cpu` or `cpu_kleidiai`), no OOM during 30 offline tasks, thermal status logged over 900s.
- **HONOR ELP-AN00**: test optional `-Pmobilecore.enableVulkan=true` build to confirm Vulkan runtime probe, `n_gpu_layers`, and sustained thermal throttling curve.

### B. iOS — iPhone 11 (signed Metal GPU run)

Prerequisites: Xcode signing team configured, iPhone 11 connected and trusted.

```bash
cd /Volumes/SanDisk/Builds/mobilecore/ios-app
./scripts/build-llama.sh iphoneos
xcodebuild \
  -project MobileCoreiOS.xcodeproj \
  -scheme MobileCoreiOS \
  -sdk iphoneos \
  -configuration Release \
  -destination 'platform=iOS,name=iPhone 11' \
  -allowProvisioningUpdates \
  build

# Install & verify on device (with SHA-256 verified GGUF):
# 1. Confirm GET /health reports accelerator="metal" and n_gpu_layers=99.
# 2. Verify SSE /v1/chat/completions, response_format json_schema, tools, and /v1/embeddings.
# 3. Record load_time_ms, first_token_ms, decode tok/s, resident_memory_mb, and thermal state.
```

---

## 5. UI v2 Multi-Tab Visual Verification (Android Emulator, Light + Dark)

- **Device**: `emulator-5554` (`openbot_api35`, `sdk_gphone64_arm64`, API `35`, `1080×2400`, `420 dpi` — explicitly **Android Emulator**, never physical device).
- **APK**: `android-app/app/build/outputs/apk/debug/app-debug.apk` (`45 MB`, SHA-256 `14bb2974e7ec9b69782c73fc999e35a720c18977e90c4349938965a0fce0e29a`; cold launch `TotalTime: 2424 ms`).
- **Build verification**: `./gradlew :app:assembleDebug` succeeded cleanly (48s). Emulator shut down cleanly via `adb emu kill` after capture.
- **Evidence directory (local)**: `/Volumes/SanDisk/Builds/mobilecore-qa-runs/ui-v2/` (UI hierarchy dumps `dump-home.xml`, `dump-settings.xml`, and `emulator.log`).

### Visual Verification Matrix (`read_file` inspected)

| Mode | Screen | Status | Key Visual Checks |
| --- | --- | --- | --- |
| Light (`uimode night no`) | Home (`首页`) | **PASS** | `#F8FAFC`/`#FFFFFF` Tier 0–1 hierarchy, Arctic Cyan `✓ Tools / ✓ JSON / ✓ Embed` pills (zero green), flat solid `#2563EB` CTA, borderless inset tiles, crisp bottom nav hairline |
| Light | Benchmark (`跑分`) | **PASS** | Borderless mode selector (`快速` / `标准` / `压力`), flat solid `#2563EB` CTA, hairline dividers in `开始前检查`, zero elevation |
| Light | Models (`模型`) | **PASS** | Flattened hairline rows, `Mobile Model Playground` (`31 个`, `固定 revision 与 SHA-256`, `0 / 31 个`, `2 个通过展示门禁`), zero box-in-box nesting |
| Light | Settings (`我的`) | **PASS** | Borderless rows with hairline dividers across `我的` and `实验室`, Arctic Cyan / Blue / Lavender icon badges and pills |
| Light | Developer API (`开发者接口`) | **PASS** | Zero route label truncation (`/health`, `/v1/models`, `/v1/chat/completions`, `/v1/embeddings`, `/metrics`, `/v1/benchmark/latest` all legible), inset URL well, crisp 3-up action cards |
| Dark (`uimode night yes`) | Home (`首页`) | **PASS** | Deep `#0B1220`/`#131E32` slate, solid `#60A5FA` CTA with `#0B1220` dark ink (high contrast, zero gradient), Arctic Cyan `#22D3EE` badges on `#12283A` (zero green) |
| Dark | Developer API (`开发者接口`) | **PASS** | Deep slate surfaces, high-contrast `GET`/`POST` badges, zero route truncation, crisp hairline dividers |
| Dark | Settings (`我的`) | **PASS** | Deep slate hierarchy, legible muted subtitles, flattened borderless rows with hairline dividers, zero green |

### Minor Non-Blocking Visual Notes

1. **Home 4-column metric strip baseline (`android-home-light.png`, `android-home-dark.png`)**: `4 核` sits ~2–3px lower than `1.2 GB`, `100%`, and `25.0°C` because the CJK glyph `核` increases the `TextView` line height relative to ASCII digits. Purely cosmetic; does not clip or impair readability.
2. **Previously noted Developer API route truncation (v0.2 initial smoke #3)**: **FIXED & VERIFIED** in UI v2 — all endpoint paths render cleanly without clipping in both Light and Dark Mode.
3. **Static capability badges while unloaded**: Unchanged by design — `✓ Tools / ✓ JSON / ✓ Embed` indicate runtime support while `/health` reports `false` until a model is loaded.
