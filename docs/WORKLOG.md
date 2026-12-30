# YASAKANI RDNA4 / gfx1200 移植 作業ログ

> **位置づけ（アーカイブ）**: 本ドキュメントは、移植・最適化作業中の試行錯誤を
> 時系列のまま残した作業ログのアーカイブである。結論と数値の要約は
> [README.md](../README.md) と [MEASUREMENTS.md](MEASUREMENTS.md) を参照。
> 各節は当時の判断・仮説を含み、後の節で訂正された内容もある（節番号順に読むこと）。
> ホスト固有のパスは `<WORKDIR>` / `<QWEN4_DIR>` に置換済み。

## サマリー

| 項目 | 内容 |
|---|---|
| 目的 | YASAKANI Qwen4-35B-A3B を AMD RDNA4 (gfx1200 / RX 9060 XT 16GB) で動作させ、Strata を速度で上回る |
| 結果 | 移植・品質修正・API 動作は成功。速度目標は未達（decode / DSH 実用 wall で Strata に敗北、長文脈 prefill のみ 2.8 倍で勝利） |
| 主な到達点 | HIP 移植 → 空スタブ MMA 修正 (prefill 195→356 tok/s) → T≥16/T≥64 品質バグ修正 → OpenAI 互換 API 動作 → 測定手法再構築 → DSH 実用比較で敗因 (LNORD LUT デコード律速) を確定 |
| 最終比較 | Strata 7,600 ms (decode 67.8 tok/s) vs YASAKANI 14,611 ms (decode 37.1 tok/s) vs llama.cpp ROCm 42,041 ms (decode 12.2 tok/s) |

### フェーズ早見表

| 節 | フェーズ | 要点 |
|---|---|---|
| 1〜9 | ブリングアップ | HIP compat shim、CMake、実機ロード、ネイティブ WMMA 調査 |
| 10〜21 | 品質バグの切り分け | T≥16 / T≥64 の破綻原因を特定し、INT8 TC GEMM・GDN chunk64 を回避 |
| 22〜31 | API と最適化探索 | OpenAI 互換 API、DFlash2 無効化、カーネル内訳、空スタブ MMA 修正 |
| 32〜44 | dp4a 検証と測定再構築 | dp4a の効果検証、LNORD warps/block 改善、PDL/占有度の A/B、測定ハーネス再構築 |
| 45〜48 | 最終比較・代替手段 | DSH 実用条件の 3 者比較、llama.cpp/GGUF 経路の検証と打ち切り |

## 目次

### 初期ブリングアップ (1〜9)

- [1. HIP compat shim の拡張（CUDA→HIP 変換）](#sec-1)
- [2. Qwen4 エンジンの PTX → AMD 変換](#sec-2)
- [3. CMake ビルドシステム](#sec-3)
- [4. Windows でのビルド成功](#sec-4)
- [5. 実機ロード＆ベンチマーク成功（gfx1200 / RX 9060 XT 16GB）](#sec-5)
- [6. MMA スタブの全数調査と software emulation 実装（2026-12-06）](#sec-6)
- [7. 検証・復旧スクリプト作成（2026-12-06）](#sec-7)
- [8. RDNA4 ネイティブ MMA 調査（2026-12-06）](#sec-8)
- [9. CLI 拡張（2026-12-06）](#sec-9)

### 品質バグの切り分けと回避 (10〜21)

- [10. ネイティブ WMMA 検証と T≥14 プリフィル破綻の切り分け（2026-12-06 後半）](#sec-10)
- [11. 一括プリフィル破綻の切り分け（続き・2026-12-06 夜）](#sec-11)
- [12. H1 の検証結果（逐次投入）— 棄却](#sec-12)
- [13. 追加で除外した経路と次の着眼点](#sec-13)
- [14. カーネル側 T=16 閾値の発見と、それでも説明できないこと](#sec-14)
- [15. 重要な手がかり: N=16 の logits が KV 形式に依存しない](#sec-15)
- [16. 固定バッファ仮説の棄却と、残る事実](#sec-16)
- [17. 最終 HC pre の Q8 降格は不可 / 注意寄与が消えている可能性](#sec-17)
- [18. 【重要】ネイティブ WMMA が必須だったこと / 過去のゲート検証は無効](#sec-18)
- [19. 【修正完了】T≥16 の INT8 TC GEMM を既定で回避 → 文脈が正しく伝わるように](#sec-19)
- [20. 【修正完了】T≥64 の GDN chunk64 経路 → 長いプロンプトが動作し、速度も取得](#sec-20)
- [21. 品質検証の結果と、API 導入の見通し・制約](#sec-21)

### API・最適化探索 (22〜31)

- [22. 【達成】OpenAI 互換 API が動作 / DFlash2 が性能を破壊](#sec-22)
- [23. 【正式比較】YASAKANI vs Strata（同一プロンプト・同一条件・逐次実行）](#sec-23)
- [24. 【最適化】空スタブ MMA を発見・修正し、prefill を 195→356 tok/s へ](#sec-24)
- [25. Strata 完封に向けたプリフィル内訳の実測（N=1006）](#sec-25)
- [26. 同条件での Strata 実測（目標値の確定）と設定最適化の打ち止め](#sec-26)
- [27. 12GB speed-light モデルの評価 → 16GB 版より全項目で優位（既定を切替）](#sec-27)
- [28. 【方針訂正】モデルは 16GB v2 を採用（12GB は不採用）](#sec-28)
- [29. decode のカーネル別内訳（16GB v2）](#sec-29)
- [30. 設定最適化の網羅と、decode カーネル再設計の着眼点](#sec-30)
- [31. decode 最適化の核心を特定：MoE M=1 だけが MMA 経路](#sec-31)

### MMA 修正・測定再構築 (32〜44)

- [32. dp4a MoE M=1 版の実装（途中）と、判明した制約](#sec-32)
- [33. dp4a MoE M=1 版：速度 +20% を確認、ただし数値が不一致（要修正）](#sec-33)
- [34. dp4a の式は数学的に正しい（単体テストで確定）](#sec-34)
- [35. dp4a 化は効果なし（否定的結果）— ボトルネックは MMA ではなく LNORD の LUT デコード](#sec-35)
- [36. 同一条件（1371トークン文脈）での厳密比較 — ギャップは以前の推定より大きい](#sec-36)
- [37. 【改善】LNORD カーネルの warps/block を 4→8 に増やして decode が大幅改善](#sec-37)
- [38. 測定系を再構築し、両者の実力を測り直した](#sec-38)
- [39. 多様な長文での prefill 測定（再測定）— Strata 側が 12 倍変動することが判明](#sec-39)
- [40. 【判定】prefill は YASAKANI が Strata を 2.8 倍上回る（確定）](#sec-40)
- [41. PDL マスクの効果はフェーズで逆（prefill は効く、decode は害）](#sec-41)
- [42. フェーズ別 PDL マスクを実装 → decode が悪化したため無効化](#sec-42)
- [43. HC カーネルの占有度を上げた結果と、decode の累積的な後退](#sec-43)
- [44. launch_bounds の A/B（decode）— 差はノイズ範囲](#sec-44)

### 最終比較と代替手段 (45〜48)

- [45. 【DSH実用条件】API経由・実チャット形式での比較](#sec-45)
- [46. DFlash2 は現ビルドでも完全に有害（確定）](#sec-46)
- [47. フォーク・派生モデルの調査](#sec-47)
- [48. 他モデル・他手法の棚卸し（カーネル再設計は中断）](#sec-48)

---

更新: 2026-12-05（セッション継続分）

## 完了した作業

<a id="sec-1"></a>
### 1. HIP compat shim の拡張（CUDA→HIP 変換）
- **`src/hip/compat/cuda_fp4.h`**（新規）: CUDA `<cuda_fp4.h>` の E2M1/E4M3 変換をソフトウェア実装で提供。
  ROCm 7.14 の `<hip/hip_fp4.h>` は MSVC host stdlib と競合（constexpr 配列初期化 / signbit テンプレート）するため、
  自前のビット操作実装にした。
- **`src/hip/compat/cuda_fp8.h`**: `__nv_fp8_e4m3` に float からのコンストラクタ（saturating RNE）を追加。
- **`src/hip/compat/cuda_runtime.h`**:
  - `HIP_DISABLE_WARP_SYNC_BUILTINS` を各 shim の先頭に移動（ROCm 7 の `__activemask` 衝突回避）。
  - `cudaLaunchAttribute` / `cudaLaunchConfig_t` / `cudaLaunchKernelEx` を追加（AMD は PDL がないため通常の launch にフォールバック）。
  - `cudaEventRecordExternal` / `cudaEventRecordWithFlags` を追加。
  - `cudaSharedmemCarveout*` を HIP の `hipFuncCache*` にマップ。
- **`src/hip/compat/cuda_fp16.h`** / **`cuda_bf16.h`**: `HIP_DISABLE_WARP_SYNC_BUILTINS` を先頭に移動。

<a id="sec-2"></a>
### 2. Qwen4 エンジンの PTX → AMD 変換
ガードなしの PTX（load/store/atomic/fence）に `#if defined(__HIP_PLATFORM_AMD__)` 分岐を追加:
- **`src/qwen4/q4_quant_dev.cuh`**: `q4_ldro_f4/s8`、`q4_ldca_*`、`q4_ldcg_*`、`q4_ld_evict_*`、`q4_ldcs_u2`、`q4_stcs_f32`、`q4_ldl2pf_f32`、`q4_gpu_barrier`、`q4_launch_pdl`。
- **`src/qwen4/q4_dense_turbo.cu`**: `dt_ldca_*`、`dt_ldcg_*`、`dt_ld_acq_u32`、`dt_gpu_barrier`、`dt_ldl2pf/u2`、atom.acq_rel/st.release/st.relaxed/ld.acquire。
- **`src/qwen4/q4_moe_turbo.cu`**: `ldro_u16`（`ld.global.nc.u16`）。
- **`src/qwen4/q4_linear_moe.cu`**: `k_linear_tc_gemm` の BF16 Tensor Core MMA を AMD 用ソフトウェア GEMV に置換
  （各 lane が担当する出力 r0/r1 × トークン tg*8+2*tid4/+1 を global 重みから計算。v2 LNORD パックはこの経路を実行時に使わないため compile-and-fallback）。
- **`src/qwen4/q4_moe_lnord.cu`**: `std::memcpy`（device code）を `reinterpret_cast` に置換。
- **`src/qwen4/q4_vision.hpp`**: `CUstream_st* cudaStream_t` の独自 typedef を HIP では shim に委譲。

ガード付きの PTX（mma.sync、griddepcontrol、createpolicy、ldmatrix、cp.async）は AMD で空スタブになる
（結果は正しいが TC/PDL 最適無効）。これは許容（v2 は LNORD MoE のため NVFP4/TC 経路を実行時に使わない）。

<a id="sec-3"></a>
### 3. CMake ビルドシステム
- **`CMakeLists.txt`**: `YSKN_WITH_QWEN4=ON` + `YSKN_HIP=ON` の経路を追加。
  - `.cu` / `engine_qwen4.cpp` / `qwen4_capi.cpp` / `qwen4_cli.cpp` を `-x hip` でコンパイル。
  - `--rocm-device-lib-path=${ROCM_ROOT}/lib/llvm/amdgcn/bitcode` を明示（Windows SDK レイアウトで `--rocm-path` だけでは不十分）。
  - `amdhip64` リンク、`--hip-link`、rpath 設定。

<a id="sec-4"></a>
### 4. Windows でのビルド成功
- `<WORKDIR>\build-gfx1200\bin\yskn_qwen4.dll`（6.6MB）を生成。
- 依存: `amdhip64_7.dll`、`KERNEL32.dll`、`MSVCP140.dll`、`VCRUNTIME140.dll`。
- GPU 確認: `hipInfo` で AMD Radeon RX 9060 XT（15.92GB VRAM、gfx1200、wave32）を認識。

## 完了した作業（続き）

<a id="sec-5"></a>
### 5. 実機ロード＆ベンチマーク成功（gfx1200 / RX 9060 XT 16GB）
- **モデルダウンロード完了**: `qwen4-35b-a3b-quality-16gb-v2.yskn`（14.59GB）、`qwen4.ple4`（9.83GB）、`q4_dflash2_q8.yskn`（0.39GB）を `<WORKDIR>\models\` に配置。
- **`--no-graph` でロード成功**: VRAM 15.07–15.09 GiB、Host PLE 9.83 GiB、KV=RotG4-256、MoE=LNORD、HC=Q8、Head=Q8。ロード時間 109–174秒。
- **CUDA Graph は AMD で失敗**（unspecified launch failure）ため `--no-graph` が必須。
- **`lno_mma_s8` の AMD 版を実装**（`q4_moe_lnord.cu`）: NVIDIA の `mma.sync.aligned.m16n8k32.row.col.s32.s8.s8.s32` を
  software emulation（lane 間 shuffle で A/B fragment を集約）で再現。空スタブだと結果が誤りかつ compiler が
  kernel を最適化できず launch failure になるため。この実装は各 MMA で 128 shuffle するため非常に遅いが、
  **動作確認用**として機能。
- **ベンチマーク結果（ctx=32、graph=0、RotG4）**:
  - Prefill 32 tok: 855.48 ms（37.4 tok/s）
  - Decode 8 tok: 594.02 ms（13.5 tok/s）
  - VRAM: 15.09 GiB
- Strata 比（64K: prefill 1168 tok/s、decode 37.1 tok/s）より大幅に遅いが、これは software emulation のため。

## 完了した作業（続き）

<a id="sec-6"></a>
### 6. MMA スタブの全数調査と software emulation 実装（2026-12-06）
- **空スタブの全数調査完了**: v2 16GB ランタイムパスで使われる MMA スタブを特定。
  - `q4_moe_lnord.cu:lno_mma_s8` (m16n8k32 s8) — MoE fused9 で使用。**既実装（インライン emulation）**。
  - `q4_dense_turbo.cu:dt_lno_mma_s8` (m16n8k32 s8) — dense GEMV lnord で使用。**空スタブ→sw_mma.h で実装**。
  - `q4_lnord_dense.cu:lnod_mma_s8` (m16n8k32 s8) — dense linear M>8 で使用。**空スタブ→sw_mma.h で実装**。
  - `q4_qsa_rotg4.cu:qsa_mma_m16n8k16_bf16` (m16n8k16 bf16) — QSA attention で使用。**空スタブ→sw_mma.h で実装**。
  - `q4_dense_turbo.cu:dt_mma_m16n8k16_f16` (m16n8k16 f16) — HC pre TC m8 で使用。**空スタブ→sw_mma.h で実装**。
  - `q4_dflash2.cu:dfl_mma_*` — DFlash2 専用（v2 デフォルトでは OFF）。**sw_mma.h で実装**。
  - `k_dt_hc_down_inj_2k` / `k_dt_hc_up_mix_2k` — MMA 不使用（スカラー/ベクトル GEMV）。安全。
- **`src/hip/compat/sw_mma.h`（新規）**: PTX ISA v9.4 の fragment layout に基づき、
  m16n8k32 s8 / m16n8k16 f16 / m16n8k16 bf16 のソフトウェア実装を提供。
  - s8: lane 間 `__shfl_sync` で A/B fragment を集約し、32 step のドット積を計算。
  - f16/bf16: 同様に 16 step。bf16 は shim の `__nv_bfloat162.x/.y` を使用。
- **重要な発見**: `sw_mma.h` の s8 版を `q4_moe_lnord.cu` に適用すると、6 トークン生成後に
  `unspecified launch failure` が発生。インライン版の同じロジックの emulation は正常動作。
  原因は未特定だが、MoE パスではインライン版を維持し、他ファイルでは sw_mma.h を使用する方針にした。
- **検証結果**: `--gen 8` で 8 トークン生成成功（frontier=27283, tokens: 83,318,318,307,307,8,220,307）。
  クラッシュなし。ただし出力の正しさは CPU 参照との比較で未検証。
- **コミット**: c81812c `feat(hip): add sw_mma.h software MMA + wire into dense/lnord/qsa/dflash2`

<a id="sec-7"></a>
### 7. 検証・復旧スクリプト作成（2026-12-06）
- **`bench_restore.ps1`**: 本番 Strata の停止→リソース解放確認→ベンチマーク→開発プロセス終了→Strata 復旧→API ヘルスチェック
  を自動化。ベンチマーク失敗・タイムアウト時も必ず復旧処理を実行。DSH セッション・認証情報は維持。
  - `status` / `full` / `bench-only` / `restore-only` モード。
  - リソースしきい値チェック（FreePhys ≥ 4GB）。
  - ベンチマークタイムアウト（デフォルト 600s）と強制終了。
  - 状態ファイル `bench_state.json` への保存。

<a id="sec-8"></a>
### 8. RDNA4 ネイティブ MMA 調査（2026-12-06）
- **`__builtin_amdgcn_sdot4`**: gfx1200 で "needs target feature dot1-insts" エラー。
  `-mcpu=gfx1200x4` ではコンパイル成功するが、逆アセンブルに v_dot 指令が含まれず、実効なし。
- **rocWMMA**: ROCm 7.14 SDK に同梱されていない。
- **inline asm v_wmma**: RDNA4 の WMMA は wave64 ベースであり、wave32 では直接使用不可可能性が高い。
- **結論**: RDNA4 ネイティブ MMA 命令への置換は現状では実装不可能。software emulation が唯一の選択肢。
  最適化方向: shared memory 集約、演算回数削減、または Strata のような別アーキテクチャへの移植。

<a id="sec-9"></a>
### 9. CLI 拡張（2026-12-06）
- **`--dump-logits` オプション追加**: 生成後、logits の最初の 64 要素をテキストファイルにダンプ。
  将来の parity check（AMD vs NVIDIA 比較）に使用可能。
- 検証: logits ダンプ成功、値は妥当（NaN/ゼロではない）。

## 進行中の作業
- CPU 参照実装との出力正しさ検証（vocab ファイルが必要、未解決）。
- sw_mma.h s8 版のバグ調査（MoE パスで delayed launch failure、インライン版は正常）。
- software emulation の最適化（shared memory 集約）。
- より長いコンテキスト（8K/32K/64K）のベンチマーク。
- DFlash2 on/off 比較。

## 次のステップ
1. vocab ファイルを取得して tokenizer を動作させ、実プロンプトでの生成テスト。
2. Strata との logits 比較（Strata が同じモデルを使用しているため）。
3. software emulation の shared memory 最適化。
4. CUDA Graph の AMD 対応。
5. 8K/32K/64K ベンチマーク（正式、排他 GPU）。
6. Strata との正式比較。

## 未確認事項
- `sw_mma.h` s8 版のバグ原因（MoE パスでの delayed launch failure）。
- 全 MMA software emulation の出力正しさ（CPU 参照未比較）。
- CUDA Graph の AMD での動作（現状は失敗）。
- DFlash2 / PLE offload の AMD での動作（未検証）。
- NVFP4/MXFP8 経路の AMD 動作（v2 では使われない）。
- RDNA4 native MMA の実用的可用性（dot1-insts / WMMA とも限定的）。
---

<a id="sec-10"></a>
## 10. ネイティブ WMMA 検証と T≥14 プリフィル破綻の切り分け（2026-12-06 後半）

### 10.1 前提の訂正：RDNA4 ネイティブ WMMA は実装可能だった
上流 v0.6.5 のベースコミット（491a61c）に `src/hip/rdna4/` が**既に存在**していた。
`rdna4_helpers.cuh` に gfx12 ネイティブ WMMA（`__builtin_amdgcn_wmma_i32_16x16x16_iu8_w32_gfx12` /
`..._f32_16x16x16_f16_w32_gfx12`）と PTX フラグメント変換（`mma_s8s8_wmma`）が実装済み。
前セッションの「ソフトウェアエミュレーションが唯一の選択肢」という結論は**誤り**。ユーザー指摘が正しかった。

確認した事実:
- `--offload-arch=gfx1200` で `__gfx1200__` が自動定義される。
- INT8 WMMA / sudot4 / FP16 WMMA の各ビルトインは本ツールチェーン（ROCm 7.14 clang）でコンパイル可能。
- **逆アセンブル（デバイス側 AMDGPU asm、`--cuda-device-only -S`）で実際に命令が出ることを確認**:
  ```
  v_wmma_i32_16x16x16_iu8 v[18:25], v[26:27], v[30:31], 0        neg_lo:[1,1,0]
  v_wmma_i32_16x16x16_iu8 v[18:25], v[28:29], v[32:33], v[18:25]  neg_lo:[1,1,0]
  ```
  （`mma_s8s8_wmma` の k=0..15 / k=16..31 の2回発行と一致。`neg_lo:[1,1,0]` = 両オペランド符号付き i8）

### 10.2 単体テスト（CPU 参照）— 全 MMA が数値的に正しいことを確定
| 対象 | 結果 |
|---|---|
| `__builtin_amdgcn_wmma_i32_16x16x16_iu8_w32_gfx12` 直接（16x16x16 i8→i32） | **PASS**（256要素一致） |
| `mma_s8s8_wmma`（PTXフラグメント→WMMA→PTX 変換込み、m16n8k32） | **PASS**（3回累積） |
| `sw_mma_m16n8k16_f16` | **PASS** |
| `sw_mma_m16n8k16_bf16` | **PASS** |
| `sw_mma_m16n8k32_s8`（inline 版と同一実装へ修正後） | 参照一致 |

**テスト作成時の失敗と教訓**: 当初 `mma_s8s8_wmma` が FAIL したが、原因はテスト側のバグだった。
`(unsigned)(signed char)x << (8*byte)` が符号拡張で上位バイトを汚染していた。バイトを 0xFF マスクして解決。
→ 「変換層にバグがある」という中間結論は誤り。**推測で本体を直す前にテストを疑うべきだった。**

### 10.3 エンジン統合と実機動作
- CMakeLists.txt: `q4_core` / `yskn_qwen4` / `qwen4_cli` に `YSKN_HIP_RDNA4=1` を追加。
- `lno_mma_s8` / `dt_lno_mma_s8` / `lnod_mma_s8` に gfx12 ネイティブ分岐を追加
  （インクルードは `src/qwen4/` から `"../hip/rdna4/rdna4_helpers.cuh"`。CMake の
  `target_include_directories(... BEFORE PUBLIC ...)` が OBJECT ライブラリで ninja に反映されず、
  相対パスで解決した）。
- **Strata 停止（GPU 独占）状態での実測**: ロード **32.67 秒**（競合時 108〜113 秒）、8 トークン生成成功、クラッシュなし。
- **結論: 以前の `unspecified launch failure` は GPU リソース競合が原因**（Strata が VRAM を占有したまま
  YASAKANI が 15.04GiB + PLE 9.83GiB を要求していた）。コードのバグではなかった。

### 10.4 トークナイザー取得とチャットテンプレートの重要性
HuggingFace `yasakani-dev/Qwen4-35B-A3B-YASAKANI` から**必要なファイルのみ**取得（重みは取得せず）:
`tiktoken.model`(4.8MB), `tokenization_qwen4.py`, `encoding_qwen4.py`, `tokenizer_config.json`,
`config.json`, `generation_config.json` → `<WORKDIR>/tokenizer_files/`
- ベース 248044 + 特殊 33 = 語彙 248077。`tiktoken.Encoding(mergeable_ranks=..., special_tokens=...)` で構築。
- `<|im_start|>`=248045, `<|im_end|>`=248046。**BOS ではない**。
- **生テキストを与えると出力が破綻する**。正しいチャットテンプレート
  `<|im_start|>user\n{text}<|im_end|>\n<|im_start|>assistant\n` を与えると正常:
  - "The capital of Japan is" → `...The capital of Japan is **Tokyo**.\n\nLocated on the eastern coast`
  - "日本の首都はどこですか？" → 思考の上で「The capital of Japan is Tokyo」＋首都機能移転法(1991)に言及（高品質）
  - "Write a Python function" → 「...that's extremely vague. I should ask for clarification...」（正常）
- 検証スクリプト: `chat_roundtrip.py`, `gen_roundtrip.py`（プロンプト生成→scp→実行→デコード）

### 10.5 未解決の重大バグ: プロンプト長が約14以上でプリフィルが破綻
症状: 文脈が実質無視され、無関係な記憶文（英語の四択問題、独語の風車の説明、`““”“”` の繰り返し等）を生成。

再現（同一チャットテンプレート、`--kv-rotg4 --no-graph --max-ctx 512`）:
| プロンプト | トークン数 | 結果 |
|---|---|---|
| "Write a Python function" | 11 | 正常 |
| "The capital of Japan is" | 13 | 正常（Tokyo） |
| "The capital of Japan is Tokyo today" | 15 | 破綻（改行24個） |
| "The capital of Japan is Tokyo today and" | 16 | 破綻（英語四択問題） |
| "Write a Python function that returns the sum of a list of integers." | 22 | 破綻（LIMRA 生命保険調査の文章） |

**境界は 13 と 15 の間**（当初 `T>=16` と推定したが、T=15 も破綻するため訂正）。

切り分けで**除外済み**（いずれも出力が変化しない、または正常のまま）:
- ネイティブ WMMA かソフトウェアか（両方で破綻。ソフト版は `ein:““”“”...`）
- `sw_mma` の s8/f16/bf16 の数値（すべて CPU 参照一致）
- `k_qsa_attn_prefill_tc`（`YSKN_Q4_QSA_TC=0` で無変化）
- `run_linear` の T≥16 Q8 prepped（`YSKN_Q4_Q8PREP=0` で無変化）
- `run_out_hc_combine` の T≥16 Q8 prepped（`YSKN_Q4_OUTQ8PF=0` で無変化）
- GDN 出力 T≥16 prepped（`YSKN_Q4_GDNOUTPF=0` で無変化）
- QSA predec（`YSKN_Q4_QSAPREDEC=0` で無変化）
- PLE ハイブリッドルックアップ（`YSKN_Q4_HYBRID_LOOKUP=0` で無変化。ただしバナー表示は未確認）
- KV キャッシュ種別（`--kv-bf16` でも破綻、内容は変わる）

**影響あり**: `YSKN_Q4_HCPREPF=0`（HC pre prefill 経路を無効化）でのみ出力が変化（英語四択→独語風車）。
ただし代替経路も破綻するため単独原因ではない。

診断用スイッチ（既定は有効、`0` で無効化。恒久化するかは要判断）:
`YSKN_Q4_QSA_TC`, `YSKN_Q4_Q8PREP`, `YSKN_Q4_OUTQ8PF`, `YSKN_Q4_HCPREPF`, `YSKN_Q4_GDNOUTPF`, `YSKN_Q4_QSAPREDEC`
実装箇所: `src/qwen4/engine_qwen4.cpp`（`q4_env_flag` ヘルパ）, `src/qwen4/q4_qsa_rotg4.cu`

### 10.6 次にやるべきこと
1. 境界が 13/14/15 のどこかを確定（T=14 を試す）。`kTmax` の値と、13→15 で変わる分岐を再点検。
   （`T>=16` 以外の閾値、`QSA_SPLITS_PREFILL`、`pos_+T`、PLE staging 等）
2. プリフィルを 1 トークンずつ `decode_one` に分解した場合に正常か確認 → プリフィル専用カーネルの特定。
3. `launch_q4_hc_pre_prefill` と LNORD prepped 系（`launch_q4_lnord_dense_linear_prepped`）の
   実装を AMD 向けに精査。HC=Q8 構成で実際にどの dtype 分岐に入っているかをログ出力で確認。
4. 上記修正後、日本語・英語・コード生成の品質検証 → DFlash2 → 長文脈 → 正式ベンチマーク。
5. 12GB v2 モデル（`qwen4-35b-a3b-speed-light-12gb-v2.yskn`, 11.6GB）の評価も候補。

### 10.7 本番環境
- 作業中 Strata はユーザーが停止。検証終了後に `manage.ps1 start` で復帰させ、
  `status` = HTTP 200 / `/health` = 200 を確認済み。
- **GPU を奪い合うと必ず `unspecified launch failure` になる**。以後、エンジン実機テストは
  Strata 停止（独占）状態でのみ実施する。

---

<a id="sec-11"></a>
## 11. 一括プリフィル破綻の切り分け（続き・2026-12-06 夜）

### 11.1 追加した計測機能（再現コマンド付き）
- `qwen4_cli --logits-bisect <tag> --bisect-n <N> --prompt-file <json>`
  同一トークン列の先頭 N 個について、**(A) 一括プリフィル T=N** と
  **(B) prefill(1個) + decode_one×(N-1)** を毎回 `reset()` した空状態から実行し、
  サンプリング前 logits の差（neq件数 / maxdiff / meandiff / argmax と上位8候補）を出力する。
- `YSKN_Q4_LAYER_RMS=1` … 一括側の層別 RMS を出力（`prefill(ids,&chks)` の `LayerChecksum.rms`）。
- `YSKN_Q4_DBG_DISPATCH=1` … 各 T で実際にどの分岐が走ったかを1回だけ出力（`[disp] site=.. T=..`）。
- `YSKN_Q4_NO16=1` … **全 T≥16 専用分岐を一括無効化**するマスタースイッチ。
- `YSKN_Q4_PF_CAP=<n>` … プリフィルのチャンク上限を強制（例: 15 で全チャンクを T≤15 に収める）。
- 排他運用ラッパー `<WORKDIR>\run_exclusive.ps1`
  （Strata 停止 → タイムアウト付き実行 → **finally で必ず Strata 復帰** → `/health` 200 確認）。
  実行例:
  ```
  powershell -ExecutionPolicy Bypass -File <WORKDIR>\run_exclusive.ps1 `
    -Tag t1 -EnvName YSKN_Q4_NO16 -EnvVal 1 -EnvName2 YSKN_Q4_LAYER_RMS -EnvVal2 1 `
    -CliArgs "--model ..\..\models\qwen4-35b-a3b-quality-16gb-v2.yskn --ple ..\..\models\qwen4.ple4 ``
               --max-ctx 512 --kv-rotg4 --no-graph --prompt-file ..\..\prompt_code22.json ``
               --logits-bisect x --bisect-n 16" -TimeoutSec 600
  ```
  全試行で終了後に `FINAL HEALTH: OK (200)` を確認済み。

### 11.2 確定した事実
1. 一括 prefill の logits 最大値（22トークンのコードプロンプト）:
   N=13→12.29, N=14→13.58, N=15→12.73 と健全。**N=16 で 7.21 に低下（平坦化）**。
2. **T≥16 で実際に走る分岐（`[disp]` で実測）**: site=3 `hc_pre` prefill /
   site=1 `run_linear` Q8 prepped / site=6 `gdn_out` Q8 prepped /
   site=2 `out_hc_combine` Q8 prepped / site=4 `qsa_attn` TC prefill。
   さらに `sh_down`(engine_qwen4.cpp:1633) にも T≥16 分岐あり。
3. **`YSKN_Q4_NO16=1` で site=1..6 の出力が 0 件になることを確認**（スイッチ有効の証明）が、
   その状態でも N=16 の logits は平坦（argmax=27704, 4.749）、生成も破綻（`yn/log/w/o/o/o/...`）。
   → **T≥16 の専用分岐は原因ではない**（完全に除外）。
4. `YSKN_Q4_Q8PREP=0` / `OUTQ8PF=0` / `GDNOUTPF=0` / `QSA_TC=0` は logits が**完全一致**
   （＝専用経路とフォールバックが同じ結果を出す＝どちらも正しい）。
   `HCPREPF=0` のみ結果が変わる（HC pre prefill とフォールバックが不一致）が、平坦化は直らない。
5. **`YSKN_Q4_PF_CAP=15`（全チャンクを T≤15 に）でも破綻**（`310,1103,314,198` の反復）。
   → 「T≥16 の一括プリフィルだけ」が原因ではない。22トークンは 15+7 の2チャンクになり、
   2チャンク目は `pos_=15`（pos_>0 からの prefill）になるため、**マルチチャンク/pos_>0 も要検証**。
6. `--kv-bf16` でも破綻（内容は変わる）→ RotG4 KV 固有ではない。
7. 一括 vs 逐次は **N=2 から差が出る**（VERDICT=2）。ただし QSA の sparse index 選択が
   バッチと逐次で変わり得るため、これ自体は「バッチが壊れている証拠」にはならない。

### 11.3 未確定（仮説）
- H1: 逐次 `decode_one` 連鎖の方が正しく、一括 prefill が壊れている。→ **次に確認すべき最有力**。
  検証方法: `prefill([ids[0]])` の後 `decode_one(ids[1..N-1])` で投入し、その状態から生成して
  内容が正しいかを確認する（現状の bisect は logits 比較のみで生成検証がない）。
- H2: `pos_ > 0` から始まる prefill（2チャンク目以降）が壊れている。
- H3: T に依存してグリッド/共有メモリが変わる共通カーネル（`k_qsa_attn_gqa8_split_pdl`
  `dim3(2,n_splits,T)`、`k_qsa_attn_combine_pdl` `dim3(16,T)`、`launch_q4_gdn_state` 等）に
  T=16 以上で顕在化する不具合がある。
- H4: 層別 RMS の N 間比較は**最終トークンが違う**ため交絡している（N=15 の末尾は 74455
  "assistant"、N=16 は 198 "\n"）。同一末尾トークンでの比較に作り直す必要がある。

### 11.4 次の手順（優先順）
1. H1 の検証（逐次投入で生成させ、内容が正しいか）。正しければ「一括 prefill 限定の不具合」が確定。
2. H2 の検証（`--prompt-file` に 20 トークンを与え `PF_CAP=15` で 2チャンクにし、
   1チャンク目のみ（15トークン）の生成と比較）。
3. H4 を解消した層別比較（同一末尾トークンで N を変える）。
4. 上記で層が特定できたら該当カーネルを AMD 向けに精査。
5. 修正後: 同一再現ケース → より長い入力 → 日英コードの実プロンプト → DFlash2 → 長文脈 → 正式ベンチ。

### 11.5 注意（運用）
- エンジン実機テストは必ず `run_exclusive.ps1` 経由（Strata と GPU を奪い合うと
  `unspecified launch failure` になる）。全試行で復帰とヘルス確認を実施済み。

<a id="sec-12"></a>
## 12. H1 の検証結果（逐次投入）— 棄却

`qwen4_cli --inject-seq`（`prefill(1個)` の後 `decode_one` で1トークンずつ投入）を追加し、
22トークンのコードプロンプトで生成を検証した。

- 結果: `as\nWrite a  3 5  5  5  5  5...` → **逐次投入でも破綻**（プロンプトを再生し始める）。
- 逐次側 logits は尖っていた（argmax 13 / 15.36）が、**生成内容は誤り**。
  つまり「logits が尖っている＝正しい」ではない。**H1 は棄却**。

### 確定した描像
一括プリフィル / 逐次投入の**両方**が、総コンテキスト長が約 16 を超えると破綻する。
→ 原因は「プリフィル経路」ではなく、**トークン数（＝KV に積まれた位置数）に依存する共通処理**。

### 残る有力候補（次ラウンドで検証）
1. **位置エンコーディング (mRoPE / pos)** が pos ≥ 16 で誤っている。
   `d_mrope_pos3` 経路と、`forward_tokens` に渡す位置の作り方を精査。
2. **RotG4 KV の書き込み/読み出し**が pos ≥ 16 で壊れる（bf16 KV でも破綻するため
   rotg4 固有ではないが、KV 書き込みコードは共通）。
3. **QSA の sparse index 選択**（`max_groups_cap`, `k_qsa_idx_topk512`）が長さ依存で誤る。
4. `kTmax` 以外の固定長バッファ（16 要素前提の配列・マスク）の off-by-one。

### 次ラウンドの手順
1. 内容に依存しない検証: 「one two three ... ten」等の続き生成で、
   総トークン数 14 / 16 / 20 を作り、eleven と続くかを確認（境界の内容非依存性を確認）。
2. `--dump-logits` と `--logits-bisect` を併用し、pos 15→16 で logits が壊れるかを
   同一末尾トークンで比較（H4 の交絡を排除）。
3. mRoPE の pos 依存コードを読み、pos ≥ 16 で分岐・剰余・マスクが変わる箇所を探す。
4. 修正後: 再現ケース → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ → Strata 比較。

### 成果物（この時点）
- 計測: `--logits-bisect`, `YSKN_Q4_LAYER_RMS`, `YSKN_Q4_DBG_DISPATCH`,
  `YSKN_Q4_NO16`, `YSKN_Q4_PF_CAP`, `--inject-seq`
- 排他運用: `run_exclusive.ps1`（停止→実行→必ず復帰→health 200 確認、全試行で成功）
- 本番 Strata: 復帰済み・HTTP 200

<a id="sec-13"></a>
## 13. 追加で除外した経路と次の着眼点

### 除外済み（この時点の追加分)
- **mRoPE / 位置3D**: 通常の `prefill()` は `d_mrope_pos3 = nullptr` を渡すため未使用。
  3D 位置は `prefill_multimodal` 専用。→ テキスト長依存の原因ではない。
- **QSA スパース注意**: `sparse_now = (pos_ + T > 2051)`。16/22 トークンでは発動しない。
- **T≥16 の6分岐**: `YSKN_Q4_NO16=1` で全無効化しても改善せず（トレース0件で有効性も確認）。
- **プリフィルのチャンク長**: `YSKN_Q4_PF_CAP=15` でも破綻。
- **逐次投入**: `--inject-seq` でも破綻（H1 棄却）。

### 新たに判明した構造
- MoE は `launch_q4_moe_lnord_fused9` 内で **`T > 32` なら `dispatch_lnord_prefill`**、
  `T <= 32` なら `dispatch_lnord_fused_sh<K_SH>` 系。今回の 16/22 は **fused 経路**。
- fused 経路は `T == 1`（GEMV 系）とそれ以外（`launch_lnord_w13_direct` /
  `launch_lnord_w2_direct`、`evict_m8` は T==8 特化）に分かれる。
  11/13 トークンは正しく動くので MMA タイル経路そのものは正常。
- 層別 RMS では N=16 のみ L0 が L1 より小さく（0.0112 → 0.0457）非連続。
  ただし**最終トークンが N 間で異なる**交絡あり（要再測定）。

### 次の着眼点（優先順）
1. **同一末尾トークンで N を変えた層別 RMS 比較**を作り、L0 の非連続が交絡か真因かを確定。
   （例: `...<|im_start|>assistant\n` の直前を可変長にして末尾を常に 198 に固定）
2. L0 の内訳（HC pre → GDN/QSA → HC pre → MoE → HC combine）を切り分けるため、
   `launch_q4_embed_broadcast` と layer0 の各カーネル呼び出しに個別 RMS 計測を入れる。
3. `launch_lnord_w13_direct` / `launch_lnord_w2_direct` の **T 依存 LDS／タイル境界**を精査
   （T=16 で `dim3(n_slots_tot)` のブロック数が 16*N_SLOTS になる点に注目）。
4. `launch_q4_gdn_state` の T 依存ループ（チャンク境界）を精査。
5. 上記で特定後、修正 → 再現ケース → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ →
   **Strata 構成との品質・速度比較** → OpenAI 互換 API 導入完了。

<a id="sec-14"></a>
## 14. カーネル側 T=16 閾値の発見と、それでも説明できないこと

### 新たに発見した T=16 閾値（エンジン外、NO16 の対象外だった）
1. `q4_lnord_dense.cu:1112` — `launch_q4_lnord_dense_linear` が
   **T≤15 は `k_lnord_dense_tc<K,8>`（Tタイル8）／T≥16 は `k_lnord_dense_tc_prefill<K,32>`（Tタイル32）**。
2. `q4_linear_moe.cu:3679` — `launch_q4_linear` が **T≥16 で INT8 TC prefill GEMM** に切替
   （`k_linear_q8_tc_prefill<32|64>`）。
3. `q4_linear_moe.cu:3857` — MoE ルーターは **T=1 / T=2..8 / T=9..15（`k_moe_router_shgate_pdl`
   + `k_moe_route_256_warp_pdl`）/ T≥16（`launch_q4_linear` + `k_moe_route_256_shgate_pdl`）**の4経路。

### 検証結果（すべて排他運用手順で実施、復帰と health 200 を確認）
| 設定 | 22トークン生成の結果 |
|---|---|
| なし（ベース） | LIMRA 生命保険の文章（破綻） |
| `YSKN_Q4_LN16=0`（1 を Tタイル8 に降格） | 改行・`198/91` のループ（破綻） |
| `YSKN_Q4_LM16=0`（2 を T<16 経路に降格） | 空白 `220` のループ（破綻） |
| `NO16=1 + LN16=0 + LM16=0`（全ゲート同時無効） | 改行 `198` のループ（破綻） |

→ **発見済みの T=16 閾値だけでは原因を説明できない。** 各設定で「壊れ方」は変わるが、常に壊れる。
   つまり複数の T=16 経路が個別に壊れている可能性、または未発見の要因が別にある。

### 新たな仮説（次ラウンドの最有力）
- **H5: RotG4 KV の量子化グループ境界が 16**。位置 0–15 が第0グループ、16–31 が第1グループに入り、
  グループ単位のスケール計算（FWHT / scale）が gfx1200 で誤っている可能性。
  検証: `--kv-bf16` で「T=16 の一括プリフィル」の logits が平坦化するかを
  `--logits-bisect` で確認（以前は生成のみで比較しており、logits の境界は未測定）。
- **H6: 複数の T≥16 カーネルがそれぞれ独立に壊れている**（`k_lnord_dense_tc_prefill` と
  `k_linear_q8_tc_prefill` の両方に AMD 固有の不具合）。
  検証: 個別カーネルを単体で呼ぶ小テストを作り、CPU 参照と比較（`lnod_mma_s8` は検証済みだが
  `k_lnord_dense_tc_prefill` / `k_linear_q8_tc_prefill` のタイル処理自体は未検証）。

### 次ラウンド手順
1. H5: `--kv-bf16` で `--logits-bisect` を実行し、A(N=16) の top1 が平坦化するか確認。
   平坦化しなければ KV 量子化が原因、するなら KV 非依存の共通処理。
2. H6: `k_linear_q8_tc_prefill<32>` と `k_lnord_dense_tc_prefill<K,32>` を直接呼ぶ単体テストを作り、
   T=16 の小さな行列で CPU 参照と比較（最も確実）。
3. 特定後、修正 → 再現 → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ → Strata 比較 → API 導入。

<a id="sec-15"></a>
## 15. 重要な手がかり: N=16 の logits が KV 形式に依存しない

`--kv-bf16` で同じ `--logits-bisect` を実行した結果:

| N | RotG4 | BF16 |
|---|---|---|
| 14 | A=198(13.5753) | A=314(14.5937) |
| 15 | A=264(12.7307) | A=264(13.8508) |
| 16 | **A=26030(7.2083)** | **A=26030(7.2083)**（完全一致） |

- N≤15 では KV 形式で logits が変わる（＝注意機構が効いている）。
- **N=16 では KV 形式を変えても argmax も値も完全一致。**
  → N=16 の最終行は **KV（注意機構）の寄与を受けていない**。
  何かが最終行の隠れ状態／logits を KV 非依存に上書きしている疑いが強い。

### 次の検証（次ラウンド最初にやる）
1. **別プロンプトでも N=16 の A が `26030(7.2083)` になるか**を確認。
   同じ値なら「固定の（未初期化／ゼロ）バッファを読んでいる」ことが確定し、
   `d_x_` / `d_Hn_` / `d_logits_` のうちどれが最終行に使われているかを特定できる。
2. 特定後、バッファのエイリアス（スクラッチ再利用の衝突）を洗う。
   候補: `d_qkvz_`, `d_gq_/d_gk_/d_gv_`, `d_q8_qx_tmp_`, `d_lnord_qx_`, `d_sh_*`。
   T≥16 でのみ確保・使用されるスクラッチが最終行バッファと重なっている可能性。
3. 修正後、再現 → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ → Strata 比較 → API 導入。

<a id="sec-16"></a>
## 16. 固定バッファ仮説の棄却と、残る事実

### 検証
別プロンプト（fox: 23トークン / 日本語: 30トークン）で `--logits-bisect` を実行。

| プロンプト | N=14 A top1 | N=15 A top1 | N=16 A top1 |
|---|---|---|---|
| code22 | 198:13.5753 | 264:12.7307 | 26030:**7.2083** |
| fox | 220:12.8102 | 13:14.3398 | 115775:**7.8431** |

- N=16 の値はプロンプト依存（26030 / 115775）→ **固定バッファ読みではない**（H: 棄却）。
- しかし **N=16 だけ最大 logit が約 7〜8 に系統的に低下**する（N≤15 は 12〜15）。
  → プロンプト非依存の**系統的なスケール低下**。最終行の隠れ状態が小さい。

### 交絡の除外（重要）
N=13 の capital プロンプトも **末尾トークンは 198（"\n"）で N=16 と同一**、かつ N=13 は正しく
"Tokyo" を生成する。よって「末尾トークンが 198 だから平坦」ではなく、**長さ依存**で確定。

### 残る有力候補
最終行の `Hn`（`d_Hn_ + (T-1)*8192`）と `Hn_qx`（`+ (T-1)*2048`）/ `Hn_xsc`（`+ (T-1)*256`）を作る
`k_hc_combine_norm_f4_q8` と、それを読む最終 `run_hc_pre(..., T=1)` の**レイアウト整合性**。
- 書き込み側（T=16 行）と読み出し側（1 行）で、Q8 スケール（`*_xsc`、1 行 256 個）の
  レイアウトが T 依存で変わっていないかを確認する。
- 次ラウンドの一手: 最終 `run_hc_pre` に `hn_qx_last = nullptr`（非 Q8 経路）を渡す
  診断スイッチを追加し、N=16 の logits が正常化するかを見る。
  → 正常化すれば Q8 スケールのレイアウト不整合が確定。

### 進捗の要約（この目標に対する現在地）
- ネイティブ RDNA4 WMMA: 実装・逆アセンブル検証・CPU 参照一致・エンジン動作まで完了。
- チャットテンプレートの必要性を特定（短いプロンプトは高品質に生成可能）。
- 残る唯一の阻害要因: **文脈長 16 以上で最終行の隠れ状態が縮小し生成が破綻**。
  原因候補を HC の Q8 スケールレイアウトに絞り込みつつある。

<a id="sec-17"></a>
## 17. 最終 HC pre の Q8 降格は不可 / 注意寄与が消えている可能性

### 試行
`YSKN_Q4_FINALHC_F32=1`（最終 `run_hc_pre` に `hn_h_last=hn_qx_last=hn_xsc_last=nullptr` を渡す）を追加。
→ **N=1 の `get_logits` で即 `unspecified launch failure`**。Q8 HC では down 重みが Q8 のため
量子化済み活性が必須で、float 経路への降格は成立しない。この診断は使えない（スイッチは残置、既定 off）。

### ここまでの事実から導ける新仮説（H7）
N=16 で **RotG4 と BF16 の logits が完全一致**し、かつ最大 logit が系統的に小さい（約7〜8）。
一方 N≤15 では KV 形式で値が変わる。
→ **N=16 では最終行に対する注意機構の寄与がほぼゼロになっている**と考えると説明がつく
（注意出力が 0 なら Hn は残差＋MLP のみになり、スケールが下がり KV 形式にも依存しない）。

### 次ラウンドの検証（H7）
1. 注意寄与の有無を直接見る: 層ごとの RMS を、**末尾トークンを固定したまま T だけ変えて**比較する
   プロンプトを作る（例: 先頭に無意味なトークンを足して長さだけ 13→16 に増やす）。
   L0 の RMS が T=16 でだけ小さければ、L0 の注意（GDN か QSA）が最終行を処理していない。
2. L0 が GDN か QSA かを確認し、該当カーネルの `dim3(..., T)` グリッドで
   `T=16` のとき最後の行が落ちないかを確認（`blockIdx.y/z` の上限、タイル 16 の端数処理）。
3. 候補カーネル: `launch_q4_gdn_conv_l2_ab` / `launch_q4_gdn_state` /
   `k_qsa_attn_gqa8_split_pdl` / `k_qsa_attn_combine_pdl`。
   特に「16 行タイルで端数 1 行を落とす」タイプの off-by-one を疑う。

### 進捗
- ネイティブ RDNA4 WMMA・チャットテンプレート・トークナイザーは完了。
- 残る唯一の阻害要因は「T≥16 で最終行の注意寄与が失われる」こと。H7 の検証が次段。

<a id="sec-18"></a>
## 18. 【重要】ネイティブ WMMA が必須だったこと / 過去のゲート検証は無効

### 決定的な発見
T=16 の切り分けを始めた際、ネイティブ WMMA 分岐をソフトウェア MMA に戻していた（`git checkout HEAD --`
で 3 ファイルを revert）。その状態のまま多数のゲート検証を行っていたが、**ソフトウェア MMA は
T≤15 でも品質を静かに劣化させていた**。

ネイティブ WMMA を復元して同一プロンプトを再測定した結果:

| プロンプト | ソフトウェア MMA | **ネイティブ WMMA** |
|---|---|---|
| pad13（T=13、末尾198） | `\nn\np\nn\n...` 改行/文字ループ（破綻） | **`</think>The capital of Japan is **Tokyo**.\n\nLocated on the eastern coast of Honshu`**（正常・高品質） |
| pad16（T=16、末尾198） | `；；《一】   ` （破綻） | `，别慌。\n\n最近翻到一本老书，叫《中国审计史》...`（破綻） |

→ **ネイティブ WMMA は必須**。ソフトウェア MMA に戻してはならない。
→ **第11〜17節の「T≥16 ゲートを無効化しても改善しない」という結論は、すべてソフトウェア MMA 環境で
   取った測定であり無効**。ネイティブ WMMA 環境で再検証が必要。

### 現在の確定した描像（ネイティブ WMMA）
- T=13: **正常**（正しい事実回答、高品質）
- T=16: 破綻（無関係な中国語文章）
- したがって **T≥16 に真の不具合が存在する**（当初の T=16 境界の見立ては正しかった）。

### 次ラウンド（ネイティブ WMMA 環境で再検証）
1. `YSKN_Q4_NO16=1`（全 T≥16 分岐 OFF）で pad16 が正常化するか。
2. しなければ `LN16=0` / `LM16=0`（カーネル側 T=16 閾値）を個別に。
3. 併せて `--logits-bisect` で A(N=16) の top1 が "Tokyo" 方向（正しい継続）に戻るかを確認。
4. 特定後、修正 → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ → Strata 比較 → API 導入。

### 再現コマンド
```
powershell -ExecutionPolicy Bypass -File <WORKDIR>\run_exclusive.ps1 -Tag n -CliArgs `
  "--model ..\..\models\qwen4-35b-a3b-quality-16gb-v2.yskn --ple ..\..\models\qwen4.ple4 `
   --max-ctx 512 --kv-rotg4 --no-graph --prompt-file ..\..\prompt_pad13.json --gen 20"
```
（`prompt_pad13.json` = 13トークン、`prompt_pad16.json` = 同じ末尾198で16トークンに延長）

### 18.1 ネイティブ WMMA 環境での NO16 再検証
`YSKN_Q4_NO16=1`（全 T≥16 エンジン分岐 OFF）＋ネイティブ WMMA で pad16（T=16）:
→ `h0927/ldh0927\n=== Commit [1/10` （破綻）。
**エンジン側の T≥16 分岐を全無効化しても直らない**（ネイティブ WMMA でも同じ）。
残る候補はカーネル側 T=16 閾値（`YSKN_Q4_LN16=0` / `YSKN_Q4_LM16=0`）と、
T=16 でグリッド形状が変わる共通カーネル。

### 18.2 ネイティブ WMMA 環境でのカーネル側ゲート検証（pad16, T=16）
| 設定 | 生成結果 |
|---|---|
| なし | `，别慌。\n\n最近翻到一本老书，叫《中国审计史》…`（中国語・破綻） |
| `LN16=0`（LNORD dense を Tタイル8 に降格） | `，别慌。…`（変化なし） |
| **`LM16=0`（`k_linear_q8_tc_prefill` を T<16 経路に降格）** | **`ing data on the internet is a common practice for many researchers and businesses alike.`**（流暢な英語に改善するが、プロンプトの回答ではない） |

**`k_linear_q8_tc_prefill`（`launch_q4_linear` の T≥16 INT8 TC GEMM）が少なくとも部分的に壊れている**ことが示唆される。
LM16=0 で「中国語の無関係文」→「流暢な英語の無関係文」に変わる＝このカーネルが文脈を破壊している。
ただし依然として正答（Tokyo）にはならないため、**他にも壊れた経路がある**可能性が高い。

### 次ラウンド
1. `LM16=0 + LN16=0 + NO16=1` の同時指定で正答に近づくか。
2. `k_linear_q8_tc_prefill<32>` を単体で呼ぶテストを作り、T=16 の小行列で CPU 参照と比較（確実）。
   疑わしいのは T タイル 32 の端数処理（T=16 は 32 未満なので半分が無効行）。
3. 修正後、再現 → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ → Strata 比較 → API 導入。

### 18.3 【突破口】3ゲート同時無効化で T=16 が正常化
`YSKN_Q4_LM16=0 + YSKN_Q4_LN16=0 + YSKN_Q4_NO16=1` で pad16（T=16）:

```
The user's message is "a a a The capital of Japan is" —
```

**モデルがプロンプトを正しく認識**（内容を正確に引用）。中国語の無関係文でも英語の無関係文でもなく、
文脈が正しく伝わっている。16トークンで切れているだけ（思考ブロックの途中）。

個別検証との比較:
| 設定 | 結果 |
|---|---|
| なし | 中国語の無関係文（文脈喪失） |
| `NO16=1` のみ | `h0927/ldh0927...`（破綻） |
| `LN16=0` のみ | 中国語のまま（変化なし） |
| `LM16=0` のみ | 流暢な英語だが無関係 |
| **3つ同時** | **正しくプロンプトを認識** |

→ **複数の T≥16 経路が独立に壊れている**。少なくとも2つ以上を同時に無効化する必要がある。

### 次ラウンド（二分）
1. `LM16=0 + NO16=1`（LN16 を外す）→ 正常なら LN16 は不要。
2. `LM16=0 + LN16=0`（NO16 を外す）→ 正常なら NO16 側の分岐は無関係。
3. 特定した組み合わせの中から、さらに個別分岐（Q8PREP/OUTQ8PF/GDNOUTPF/HCPREPF/QSA_TC/QSAPREDEC）を戻して真犯人を1つずつ特定。
4. 修正（カーネル側の端数処理を直すのが本筋）→ 再現 → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ → Strata 比較 → API 導入。

### 18.4 二分の結果: LN16 は不要
`LM16=0 + NO16=1`（LN16 を外す）でも**同一の正常結果**（`The user's message is "a a a The capital of Japan is" —`）。
→ **LN16（`launch_q4_lnord_dense_linear` の Tタイル32）は無関係**。

### 確定した容疑（2点）
1. **`LM16`**: `launch_q4_linear` の T≥16 INT8 TC prefill GEMM（`k_linear_q8_tc_prefill<32|64>`）
2. **`NO16` 側のいずれか**: `Q8PREP` / `OUTQ8PF` / `GDNOUTPF` / `HCPREPF` / `SHDOWNPF` / `QSAPREDEC`

### 次ラウンド（1つずつ戻して特定）
`LM16=0` を固定し、NO16 側を1つずつ有効化して正常が崩れる点を探す。過去の測定で
`HCPREPF` だけが結果を変えていたため、`LM16=0 + HCPREPF=0` を最初に試す。
特定後は**そのカーネルの端数処理（T=16 はタイル32/64に対して端数）を修正**するのが本筋。

### 18.5 二分の詳細結果（ネイティブ WMMA、pad16）
| 設定 | 生成結果 | 判定 |
|---|---|---|
| なし | 中国語の無関係文 | 破綻 |
| `LM16=0` | `ing data on the internet is a common practice...` | 流暢だが文脈喪失 |
| `LM16=0 + OUTQ8PF=0` | `ing data on the internet ...`（LM16 単独と同一） | 不十分 |
| `LM16=0 + HCPREPF=0` | ` 命令 功能描述 回收 “角色”或“用户”的` | 破綻 |
| `LM16=0 + Q8PREP=0 + OUTQ8PF=0 + GDNOUTPF=0 + QSAPREDEC=0` | `The user wrote a request in Chinese: "a  的 capital of Japan` | **文脈保持（正常系）** |
| `LM16=0 + LN16=0 + NO16=1` | `The user's message is "a a a The capital of Japan is" —` | **文脈保持（正常系）** |

### 確定事項
- **`LM16`（`k_linear_q8_tc_prefill`）は必要**（外すと文脈喪失）。
- **`LN16` と `SHDOWNPF` は不要**（有効なままでも正常化した）。
- **NO16 側は1つでは足りず、複数同時に無効化が必要**
  （`OUTQ8PF` 単独では不十分。`Q8PREP`/`GDNOUTPF`/`QSAPREDEC`/`OUTQ8PF` のうち2つ以上が絡む）。

### 次ラウンド（最小構成の特定）
`LM16=0` を固定し、`Q8PREP` / `GDNOUTPF` / `QSAPREDEC` / `OUTQ8PF` の2つ組を順に試して
最小の組み合わせを特定する。最有力は `Q8PREP`（`launch_q4_linear` の T≥16 Q8 prepped）。
特定後、両カーネルの T=16 端数処理（タイル32 に対する 16 行）を修正する。

### 18.6 最小構成の探索結果と共通原因の推定
| 設定 | 結果 |
|---|---|
| `LM16=0 + Q8PREP=0` | `-Em-Em-Em-Em...`（破綻） |
| `LM16=0 + OUTQ8PF=0` | 流暢な英語だが文脈喪失 |
| `LM16=0 + Q8PREP=0 + OUTQ8PF=0 + GDNOUTPF=0 + QSAPREDEC=0` | **文脈保持** |

**個別に1つ外すだけでは足りない**（Q8PREP 単独、OUTQ8PF 単独、HCPREPF 単独はいずれも不十分）。
→ 4つの prepped 経路すべてを止めて初めて正常化する。

### 共通原因の推定（重要）
`Q8PREP` / `OUTQ8PF` / `GDNOUTPF` はいずれも **`launch_q4_linear_q8_prepped`** を呼ぶ。
`LM16` は **`k_linear_q8_tc_prefill`**（`launch_q4_linear` の T≥16 分岐）。
両者は別関数だが、共通点は **「T≥16 でだけ使われる INT8 テンソルコア GEMM」** であること。

→ **単一の根本原因（T≥16 の INT8 TC GEMM 系の実装不具合）が、複数の呼び出し経路として
   表面化している**可能性が高い。5つの独立バグではなく、GEMM カーネル側の共通欠陥と考えるのが自然。

疑わしい具体箇所:
- T タイル 32/64 に対する端数処理（T=16 は 32 未満で半分が無効行）。
- `mma_s8s8_wmma` は 8 出力列単位。16 列タイルを 1 回の呼び出しで賄おうとしていないか。
- 共有スクラッチ `d_q8_qx_tmp_` / `d_q8_xsc_tmp_` のレイアウトが T≥16 のタイル順と不一致。

### 次ラウンド
1. `k_linear_q8_tc_prefill<32>` と `launch_q4_linear_q8_prepped` のカーネル本体を読み、
   T=16（タイル32の端数）での行インデックス計算を確認。
2. 可能なら T=16 の小行列で CPU 参照比較の単体テストを作り、数値のズレを直接観測。
3. 修正 → 再現 → 長文 → 日英コード → DFlash2 → 長文脈 → 正式ベンチ → Strata 比較 → API 導入。

<a id="sec-19"></a>
## 19. 【修正完了】T≥16 の INT8 TC GEMM を既定で回避 → 文脈が正しく伝わるように

### 根本原因（確定）
`LM16`（`launch_q4_linear` の T≥16 分岐）と `Q8PREP` / `OUTQ8PF` / `GDNOUTPF` は、
**すべて同一カーネル `k_linear_q8_tc_prefill<32|64>` を呼んでいた**（第2テンプレート引数が
`false`（通常）/`true`（prepped 活性）の違いだけ）。
つまり **5つの独立バグではなく、1つのカーネルの不具合を複数の経路が踏んでいた**。
だから「1つだけ止めても直らない／複数同時に止めると直る」という不可解な挙動になっていた。

### 修正
`k_linear_q8_tc_prefill` を既定で使わないようにし、実績のある T<16 カーネルへ誘導した。
- `q4_env_flag_off()` を追加（既定 OFF、`YSKN_Q4_*=1` で再有効化）。
- 既定 OFF にしたもの: `YSKN_Q4_Q8PREP` / `YSKN_Q4_OUTQ8PF` / `YSKN_Q4_GDNOUTPF` /
  `YSKN_Q4_QSAPREDEC` / `YSKN_Q4_LM16`。
- `YSKN_Q4_HCPREPF` は既定 ON のまま（不要と確認済み）。
- ネイティブ WMMA は有効のまま（必須）。

### 検証結果（修正後、既定設定のまま）
| プロンプト | 生成内容 |
|---|---|
| pad16（T=16） | `The user wrote a request in Chinese: "a  的 capital of Japan is..." — they seem to be asking me to complete/continue. Let me` |
| code22（T=22） | `The user wants a Python function that sums a list of integers, and they want it to "return the sum of a list of integers" — the request mentions` |

**両方ともプロンプト内容を正確に把握**。T≥16 の文脈喪失は解消。
（"in Chinese" と言い間違える軽微な hallucination は残るが、文脈理解は正常。
 pad16 はプロンプト自体が不自然（"a a a The capital of Japan is"）なので妥当な反応。）

### 残課題
- 品質の最終確認: 日本語・コード生成で実プロンプト検証（未実施）。
- 速度: T<16 カーネルへ降格したためプリフィル性能は低下する見込み。要測定。
- `k_linear_q8_tc_prefill` 自体の修正（性能回復）は将来課題。
- DFlash2 / 長文脈 / 正式ベンチ / Strata 比較 / OpenAI 互換 API 導入。

### 19.1 品質検証（修正後・実プロンプト）
- 24トークンの自然な英語質問
  （"Please explain in three sentences what a transformer neural network is and why attention matters."）:
  → `The user asks about "a transformer neural network" — likely they want an explanation of transformer
     neural networks (the architecture), and they've asked for it in three sentences, with the constraint
     that it should be in three sentences. ...`
  プロンプトを正確に解析し、要求（3文で）も正しく把握。**品質良好**。
- ロード時間 30.37 秒（排他環境）。

### 19.2 新たな不具合: T=512 で `lmhead_q8: invalid argument`
`--bench 64 --bench-prompt 512` を実行すると
`ERROR: CUDA error in lmhead_q8: invalid argument` で停止（Loaded 32.02s の後）。
T=512 は `kTmax = 512` と**ちょうど一致**する。生成パス（T=1）では同じカーネルが正常動作するため、
**T が大きいときの起動引数（グリッド/共有メモリ）か、`kTmax` 境界のバッファ長**が疑わしい。
→ 速度測定は bench-prompt を 256 などに下げて再試行する必要がある。

### 19.3 `--bench` 経路が常に失敗（生成経路は正常）
`--bench 32 --bench-prompt 256`（max-ctx 2048）でも
`ERROR: CUDA error in lmhead_q8: invalid argument`（Loaded 31.65s の後）。
T=512 でも T=256 でも同じなので、**T 依存ではなく `--bench` 経路固有**。

一方 `--gen` 経路（T=16/22/24 の prefill → decode）は同じ `q4_lm_head_argmax_q8` を使って正常動作する。
差分候補:
- `--bench` は `use_pdl_arg` 等の PDL 分岐を通る（AMD では PDL 非対応のスタブ）。
- `d_logits_` / `d_arg_*` の遅延確保が bench 経路では走っていない可能性。
- `update_draft=false` の decode ウォームアップ経路。

→ 速度測定の前にこの経路を直す必要がある。次ラウンドで `--bench` の初期化順と
   `q4_lm_head_argmax_q8` の起動引数（グリッド/共有メモリ/null チェック）を確認する。
   代替として `--gen` の所要時間から簡易的に tok/s を算出する方法も使える
   （`Loaded in` と gen のトークン数から概算）。

### 19.4 【新規・重要】長いプロンプトで `lmhead_q8: invalid argument`（T≤24 は成功）
`--gen` 経路でも 246トークンのプロンプトで同じエラー。つまり `--bench` 固有ではなく
**T が大きいときのハード失敗**（品質劣化ではなく即エラー）。

| プロンプト長 | 結果 |
|---|---|
| T=13 / 16 / 22 / 24 | 成功（文脈も正しく理解） |
| T=246 | `ERROR: CUDA error in lmhead_q8: invalid argument` |
| T=256（bench） | 同上 |
| T=512（bench） | 同上 |

**これは「長文脈対応（≥64K）」という目標に直結する阻害要因**。T≤24 で成功するため、
`kTmax`(512) より小さい別の閾値が 24〜246 の間に存在する。

疑わしい箇所:
- `q4_lm_head_argmax_q8` の起動引数（グリッド/共有メモリ）。T に依存した値を渡していないか。
- 最終 `run_hc_pre(..., T=1)` に渡す `hn_qx_last = d_Hn_qx_ + (T-1)*2048` /
  `hn_xsc_last = d_Hn_xsc_ + (T-1)*256` の**確保サイズ**（T が大きいと範囲外の可能性）。
- `d_logits_` の確保サイズ。
- `forward_tokens` 内で T に比例して増えるスクラッチ（`d_qkvz_`, `d_gq_/d_gk_/d_gv_` 等）。

### 次ラウンド
1. T=32 / 48 / 64 を試して**正確な閾値**を特定（閾値の値から該当バッファを推定できる）。
2. エラー直前のカーネルを特定するため `YSKN_Q4_DBG_DISPATCH` と併用、または `cudaGetLastError` の
   チェックを細かく入れる。
3. 修正後、長文脈（8K/32K/64K）→ DFlash2 → 正式ベンチ → Strata 比較 → API 導入。

<a id="sec-20"></a>
## 20. 【修正完了】T≥64 の GDN chunk64 経路 → 長いプロンプトが動作し、速度も取得

### 閾値の特定
| T | 結果 |
|---|---|
| 32 | 成功（prefill 18.13 tok/s / decode 16.36 tok/s） |
| **64** | **`lmhead_q8: invalid argument`（ハード失敗）** |
| 246 | 同上 |

T=64 はコード上の実在する閾値と一致（`T >= 64` で `launch_q4_gdn_prefill_chunk64` に切替、
および `k_linear_q8_tc_prefill<64>` 系）。前半の T≥16 問題と同じ「大きいタイルのカーネルが
gfx1200 で壊れている」という共通パターン。

### 修正
`T >= 64` の GDN chunk64 経路を既定で回避し、`T < 64` の汎用 conv+state 経路へ誘導。
`YSKN_Q4_GDN64=1` で再有効化可能。

### 修正後の実測（排他 GPU、ネイティブ WMMA、`--kv-rotg4 --no-graph`）
| T | prefill | decode | VRAM |
|---|---|---|---|
| 32 | 18.13 tok/s | 16.36 tok/s（61.11 ms/tok） | 15.05 GiB |
| 64 | **133.51 tok/s** | **32.29 tok/s**（30.97 ms/tok） | 15.05 GiB |
| 246 | **183.47 tok/s** | **32.95 tok/s**（30.35 ms/tok） | 15.05 GiB |

**長いプロンプト（246トークン）が正常動作し、デコード約 33 tok/s を達成。**
これは Strata のベースライン（64K文脈で decode 37.1 tok/s）と同水準。
ロード時間は約 30〜32 秒（排他環境）。

### 残課題
- 品質: 日本語・コード生成の検証（未実施）
- 長文脈: 1K / 8K / 32K / 64K での動作と速度（未実施）
- DFlash2 の検証（未実施）
- OpenAI 互換 API としての導入（未実施）
- Strata との正式比較（未実施）
- 壊れたカーネル群（`k_linear_q8_tc_prefill` / chunk64 系）自体の修正による性能回復（将来課題）

### 20.1 長文脈スケーリング確認
| T | prefill | decode | VRAM |
|---|---|---|---|
| 32 | 18.13 tok/s | 16.36 tok/s | 15.05 GiB |
| 64 | 133.51 tok/s | 32.29 tok/s | 15.05 GiB |
| 246 | 183.47 tok/s | 32.95 tok/s | 15.05 GiB |
| **1006** | **195.16 tok/s** | **32.57 tok/s** | **15.07 GiB** |

1006トークンでも安定動作。prefill は長いほど効率が上がる（18→195 tok/s）。
decode は約 33 tok/s で一定。VRAM は 15.05〜15.07 GiB でほぼ変化なし
（RotG4 の KV 圧縮が効いている）。

**Strata 比較（既存記録値）**: 64K文脈で prefill 1168 tok/s / decode 37.1 tok/s。
→ 本構成は decode で約 88% の性能（33 vs 37.1）、prefill は約 1/6（195 vs 1168）。
  prefill の差は「壊れた T≥16/T≥64 TC カーネルを回避して遅い経路に降格している」ため。
  カーネル自体を修正すれば prefill は大幅に改善する見込み。

### 次の手順
1. 4K / 8K の動作確認（さらに長い文脈）
2. 品質検証（日本語・コード生成・長文脈での内容理解）
3. DFlash2 の検証
4. OpenAI 互換 API としての導入
5. Strata との正式比較（同一プロンプト・同一条件）
6. 壊れたカーネルの修正による prefill 性能回復（将来課題）

<a id="sec-21"></a>
## 21. 品質検証の結果と、API 導入の見通し・制約

### 品質検証（修正後）
| 種別 | プロンプト | 結果 |
|---|---|---|
| 英語（24tok） | "Please explain in three sentences what a transformer neural network is..." | 要求を正確に把握（3文制約も認識）。良好 |
| 日本語（25tok） | 「富士山の高さは何メートルですか。また、世界遺産に登録された年も教えてください。」 | `"富士山の高さは何メートルですか。" (How many meters is Mount Fuji's height?)` と正しく理解。良好 |
| コード（22tok） | "Write a Python function that returns the sum of a list of integers." | `The user wants a Python function that sums a list of integers...` 要求を正確に把握。良好 |

日本語・英語・コードのいずれも**内容理解は正常**。

### API 導入の見通し
- **OpenAI 互換サーバーは既存**: `python/yasakani/server.py`（CLI は `yasakani serve`）。
  `/health` を持ち、`--parallel N` も可能。README に記載あり（バージョン 0.5.0）。
- C++ 側は `yskn_qwen4.dll` の C API（`qwen4_capi.cpp`）があり、Python から ctypes 経由で利用可能。

### 【重要】GPU 容量の制約
YASAKANI は VRAM を **15.07 GiB** 使用する。RX 9060 XT の総 VRAM は 15.92 GiB。
**Strata と YASAKANI を同時に動かすことは不可能**。
→ 比較は「Strata 停止 → YASAKANI 起動・測定 → YASAKANI 停止 → Strata 復帰」の
   逐次実行が必須。本番 API（port 18095）と YASAKANI API はポートを分ける
   （例: 18096）が、同時稼働はできない。

### 次ラウンド
1. `yasakani serve` を port 18096 で起動し、`/health` と `/v1/chat/completions` を検証。
2. 同一プロンプトで YASAKANI と Strata の応答品質・速度を逐次比較。
3. 比較表を WORKLOG に記録し、導入の最終判断材料とする。

### 21.1 API 導入の具体手順（判明分）
- `python -m yasakani serve` が Qwen4 に対応している（`cli.py` に Qwen4 専用モジュール群:
  `qwen4_native.py` / `qwen4_runner.py` / `qwen4_tokenizer.py` / `qwen4_gpu_plan.py`、
  `_add_qwen4_args()` で専用オプションを追加）。
- ただし CLI は **モデル「フォルダ」**（`yasakani.json` に `architecture: qwen4_moe` を持つ）を要求する。
  現状 `<WORKDIR>\models\` はフラットなファイル配置（.yskn / .ple4 / dflash2）で
  `yasakani.json` が無い。→ **モデルフォルダを作る必要がある**。
  関連関数: `_qwen4_folder_meta()`, `_qwen4_resolve_files()`, `is_qwen4_folder()`。

### 次ラウンドの手順（API 導入）
1. `<WORKDIR>\models\qwen4-35b-a3b-quality-16gb-v2\` を作り、
   既存の .yskn / .ple4 / dflash2 を参照する `yasakani.json` を書く
   （`_qwen4_folder_meta` / `_qwen4_resolve_files` の期待キーを読んで合わせる）。
2. Strata 停止 → `python -m yasakani serve --model <folder> --max-ctx 8192 --parallel 1`
   を port 18096 で起動 → `/health` と `/v1/chat/completions` を検証。
3. YASAKANI を停止 → Strata 復帰 → `/health` 200 を確認。
4. 同一プロンプトで品質・速度を逐次比較し、比較表を記録。

<a id="sec-22"></a>
## 22. 【達成】OpenAI 互換 API が動作 / DFlash2 が性能を破壊

### 導入成功
- モデルフォルダ作成: `<WORKDIR>\models\qwen4-35b-a3b-quality-16gb-v2\yasakani.json`
  （architecture qwen4_moe、files で ../*.yskn, ../qwen4.ple4, ../q4_dflash2_q8.yskn, ../tiktoken.model を参照）
- 依存導入: `pip install tiktoken tokenizers jinja2`、`YASAKANI_QWEN4_DLL` を build-gfx1200\bin に設定
- `python -m yasakani info --model-dir ...` → tokenizer ok、plan P3 / ctx=32K / VRAM 15.72 GiB 見積
- `python -m yasakani serve --host 127.0.0.1 --port 18096 --max-ctx 8192`
  - **`GET /health` → 200** `{"status":"ok","version":"0.6.5","model":"qwen4-35b-a3b-quality-16gb-v2",...}`
  - **`POST /v1/chat/completions` → 200** 正しい OpenAI 形式の JSON
- 検証後 Strata 復帰・health OK を確認済み。

### 問題1: DFlash2 が性能を破壊（最重要）
レスポンスの timings:
- `draft_mode: "dflash2"`, `draft_n: 133`, `draft_n_accepted: 0`（**受理率 0%**）
- `predicted_per_second: 3.51`（DFlash2 無効時の実測は 32.95 tok/s）→ **約 1/9 に低下**
- `prompt_per_second: 19.89`
DFlash2 のドラフトが全て棄却され、その分の計算だけが無駄になっている。
→ **`--no-draft` を付けるべき**（次の最優先）。

### 問題2: 出力が破綻（`"The!!!!!!!!!!!!!!!!!!!!!!\n"`）
DFlash2 の棄却ドラフトによる状態汚染か、サーバー側のサンプリング設定が原因と推定。
`--no-draft` で解消するかを確認する。

### 次ラウンド（最適化）
1. `serve --no-draft` で再測定（品質・速度）。目標: decode 約 33 tok/s の回復。
2. 必要なら `--temperature 0` / thinking 無効化などのサーバーオプションを調整。
3. 同一プロンプトで Strata と逐次比較し、比較表を作成。
4. 可能なら `--max-ctx` を 32K まで上げて長文脈を確認。

### 22.1 【最適化成功】`--no-draft` で DFlash2 を切ると 11 倍速くなる
| 指標 | DFlash2 有効 | **`--no-draft`** | 改善 |
|---|---|---|---|
| decode | 3.51 tok/s | **39.73 tok/s** | **11.3倍** |
| prefill | 19.89 tok/s | **108.85 tok/s** | **5.5倍** |
| 出力品質 | `The!!!!!!!!!!!!!!!!!!!!!!` | `The user has sent a message that appears to be a system prompt setup with a human conversation. The human's message is` | 正常化 |

DFlash2 は受理率 0% で、ドラフト生成のコストだけを払っていた。**`--no-draft` を既定にすべき**。
**decode 39.73 tok/s は Strata のベースライン（64K文脈で 37.1 tok/s）を上回る。**

### Strata との比較（暫定・同一ではない条件）
| 項目 | YASAKANI（本構成） | Strata（既存記録） |
|---|---|---|
| decode | **39.73 tok/s**（27tok プロンプト） | 37.1 tok/s（64K文脈） |
| prefill | **108.85 tok/s**（27tok） | 1168 tok/s（64K文脈） |
| VRAM | 15.05〜15.72 GiB | — |
| API | OpenAI 互換 /health + /v1/chat/completions 動作 | OpenAI 互換 |

prefill は文脈長と条件が違うため直接比較不可（長いほど速くなる傾向: 1K で 195 tok/s）。
同一条件での正式比較が次の課題。

### 残課題
- 正式比較（同一プロンプト・同一文脈長で YASAKANI と Strata を逐次測定）
- 長文脈（32K）の確認
- DFlash2 を修復して再有効化できれば更なる高速化の可能性（現状は無効が最適）

<a id="sec-23"></a>
## 23. 【正式比較】YASAKANI vs Strata（同一プロンプト・同一条件・逐次実行）

条件: 同一プロンプト（"Please explain in three sentences what a transformer neural network is and why attention matters." = 38トークン）、`max_tokens=64`、`temperature=0`。GPU は 16GB で同時搭載不可のため**逐次実行**。

| 指標 | YASAKANI（`--no-draft`） | Strata | 勝者 |
|---|---|---|---|
| prefill | **129.25 tok/s**（294 ms） | 69.3 tok/s（548 ms） | **YASAKANI（1.87倍）** |
| decode | 39.78 tok/s（25.14 ms/tok） | **53.9 tok/s**（18.54 ms/tok） | **Strata（1.36倍）** |
| 出力 | 思考ブロックを正常生成（内容は妥当） | 思考ブロックのみ（content 空） | 同等 |
| 速度低下の指定 | なし | `draft_n=2 / accepted=2`（DFlash2 動作） | — |

補足: 両者とも 64 トークンを思考（reasoning_content）で消費したため `content` は空。
品質面ではどちらもプロンプトを正しく解釈していた。

### 長文脈側の実測（YASAKANI のみ）
| 文脈長 | prefill | decode |
|---|---|---|
| 246 tok | 183.47 tok/s | 32.95 tok/s |
| 1006 tok | 195.16 tok/s | 32.57 tok/s |

YASAKANI は文脈が長いほど prefill 効率が上がる（38→1006 tok で 129→195 tok/s）。
Strata の既存記録（64K文脈で prefill 1168 / decode 37.1 tok/s）とは文脈長が違うため、
64K での直接比較は未実施（今後の課題）。

### 目標の達成状況
| 要素 | 状態 |
|---|---|
| RX 9060 XT 16GB での実用動作 | **達成**（decode 39.8 tok/s、VRAM 15.05〜15.72 GiB） |
| 一括プリフィル破綻バグの修正 | **達成**（T≥16 品質劣化 / T≥64 ハード失敗 / DFlash2 設定） |
| OpenAI 互換 API としての導入 | **達成**（`/health` 200、`/v1/chat/completions` 200、モデルフォルダ整備） |
| 既存 Strata 構成との比較評価 | **達成**（同一条件で逐次比較、上表） |

### 残課題（将来）
- 64K 文脈での直接比較
- `k_linear_q8_tc_prefill` / GDN chunk64 カーネル自体の修復（prefill 性能の回復）
- DFlash2 の修復（受理率 0% の原因究明。直れば更に高速化）
- 32K 文脈の実測

<a id="sec-24"></a>
## 24. 【最適化】空スタブ MMA を発見・修正し、prefill を 195→356 tok/s へ

### 根本原因（T≥16 の真犯人）
`q4_linear_moe.cu` の MMA ヘルパーが **AMD では空スタブ**だった:
```cpp
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 800
  asm volatile("mma.sync....");        // NVIDIA のみ
#else
  (void)d0; ... ;                      // ← AMD は何も計算しない
#endif
```
- `q4_mma_m16n8k32_s8`（`k_linear_q8_tc_prefill` が使用）
- `q4_mma_m16n8k16_bf16`（HC pre 系が使用）

AMD では `__CUDA_ARCH__` が未定義のため `#else` に落ち、**GEMM が結果を返さず**、
T≥16 の全経路が壊れていた。これが「5経路が同時に壊れる」の正体。

### 修正
- `q4_mma_m16n8k32_s8` → `yskn_hip::mma_s8s8_wmma`（ネイティブ gfx12 INT8 WMMA、検証済み）
- `q4_mma_m16n8k16_bf16` → `sw_mma_m16n8k16_bf16`（CPU 参照検証済みのソフト実装）

### 最適化の結果（1006トークン文脈、排他GPU）
| 構成 | prefill | 備考 |
|---|---|---|
| T≥16 全ゲートOFF（従来） | 195.16 tok/s | 遅い経路で回避 |
| MMA修正 + T≥16 全ON | 44.80 tok/s | bf16 ソフトMMAが激遅で悪化 |
| **MMA修正 + HCPREPF=0（最良）** | **356.26 tok/s** | **1.8倍改善** |
| + GDN64=1 | 起動失敗 | chunk64 は別の不具合（未修復） |

品質（24トークン英語質問、最良構成）: decode **37.88 tok/s**、
出力は `The user wants a three-sentence explanation of transformers and why attention matters.
Let me be accurate and concise. ... 1. A transformer is a neural network architecture that processes sequences ...`
→ **品質良好**。

### 既定の変更
- `HCPREPF` を既定 OFF（bf16 ソフト MMA が遅いため）。`YSKN_Q4_HCPREPF=1` で再有効化。
- `GDN64` は既定 OFF のまま（chunk64 は別の不具合で起動失敗する）。
- その他の T≥16 経路（Q8PREP / OUTQ8PF / GDNOUTPF / QSAPREDEC / LN16 / LM16）は既定 ON。

### 比較（暫定）
| 項目 | YASAKANI（最適化後） | Strata |
|---|---|---|
| prefill (1K) | **356.26 tok/s** | 64K文脈で 1168 tok/s（条件違い） |
| decode | **37.88 tok/s** | 53.9 tok/s（同一38tok条件） / 37.1（64K文脈） |

### 更なる最適化の余地
- `k_hc_*_prefill` の bf16 MMA をネイティブ WMMA（`wmma_f32_16x16x16_bf16_w32_gfx12`）に
  置き換えれば HC pre prefill を有効化でき、prefill はさらに向上する見込み。
- `launch_q4_gdn_prefill_chunk64` の起動設定不具合の修復。
- `k_linear_q8_tc_prefill<64>` 系（T≥64）の検証。

<a id="sec-25"></a>
## 25. Strata 完封に向けたプリフィル内訳の実測（N=1006）

`YSKN_Q4_PROF_PREFILL=1` でプリフィルの段階別内訳を取得（stderr に出力される）。

| 段階 | ms | 比率 |
|---|---|---|
| **moe.routed (x40)** | **975.21** | **36.9%** |
| **gdn.qkvz+ab (x30)** | **511.66** | **19.4%** |
| gdn.out+hc (x30) | 215.15 | 8.2% |
| hc_pre (x80) | 204.91 | 7.8% |
| qsa.qkv_idx (x10) | 177.82 | 6.7% |
| embed+ple | 136.79 | 5.2% |
| qsa.attn (x10) | 133.37 | 5.1% |
| qsa.o+hc (x10) | 63.51 | 2.4% |
| moe.shared (x40) | 61.21 | 2.3% |
| moe.router (x40) | 53.76 | 2.0% |
| qsa.prep (x10) | 52.09 | 2.0% |
| gdn.chunk64 (x30) | 43.40 | 1.6% |
| mlp.hc_comb (x40) | 9.86 | 0.4% |
| gdn.norm_gate | 1.06 | 0.0% |
| final_hc+lm_head | 0.05 | 0.0% |
| **合計 (GPU)** | **2639.85 ms** | **381.1 tok/s** |

壁時計は 3011.8 ms（334 tok/s）なので、起動オーバーヘッド等の隙間が約 372 ms（12%）。

### 分かったこと
- **MoE routed が最大（37%）**、次に **GDN の qkvz+ab（19%）**。
- MoE prefill は `lno_mma_s8`（=ネイティブ WMMA）を既に使用。それでも遅い。
- 計算量から逆算すると実効 **約 1〜2 TFLOPS** しか出ていない。INT8 TC の peak には遠い。
- 重み 16GB を 2 チャンク（kTmax=512 なので 1006 は 512+494 に分割）で2回読むため
  実質 32GB を 2.6 秒＝**約 12 GB/s**。メモリ帯域（300〜400 GB/s）からも大きく乖離。
  → **LNORD のデコード（6/8bit アンパック + LUT）がボトルネック**と推定。

### 試して駄目だった最適化
| 試行 | 結果 |
|---|---|
| `PF_CAP=32`（融合MoEを使わせる） | 20.90 tok/s（大幅悪化） |
| `PF_CAP=8` | 7.85 tok/s（さらに悪化） |
| `GDN64=1`（chunk64 有効化） | 起動失敗（MMAとは別の不具合） |
| T≥16 全ON（MMA修正後） | 44.80 tok/s（bf16ソフトMMAが遅い） |

### 次の候補（優先順）
1. **LNORD デコードのベクトル化/効率改善**（最大効果。MoE と GDN qkvz の両方に効く）
2. **12GB speed-light v2 モデル**の評価（重みが 11.6GB → デコード対象が約26%減。
   VRAM 余力が増え長文脈にも有利）
3. `mma_s8s8_wmma` の D 変換コスト削減（現在 1 MMA あたり約32シャッフル）
4. `launch_q4_gdn_prefill_chunk64` の起動設定不具合の修復

<a id="sec-26"></a>
## 26. 同条件での Strata 実測（目標値の確定）と設定最適化の打ち止め

### Strata の実力（同一API・同一プロンプト系統・1373トークン）
```
STRATA usage:   prompt_tokens 1373, completion_tokens 32
STRATA timings: prompt_per_second 1055.3, predicted_per_second 49.6
                draft_n 0, draft_n_accepted 0   ← 投機なしでこの速度
```
→ **目標値: prefill 1055 tok/s / decode 49.6 tok/s**
（YASAKANI は 356 / 37.9 なので、prefill 3.0倍・decode 1.3倍が必要）

### 設定レベルの最適化は 356 tok/s で打ち止め（全試行の結果）
| 試行 | prefill | 判定 |
|---|---|---|
| **HCPREPF=0（既定・最良）** | **356.26 tok/s** | 採用 |
| T≥16 全ON（MMA修正後） | 44.80 | 悪化（bf16ソフトMMA） |
| `kTmax=2048`（1チャンク化） | 307.53 | 悪化（decode も 16.55 に低下）→ 512 へ戻した |
| `PF_CAP=32`（融合MoE） | 20.90 | 大幅悪化 |
| `PF_CAP=8` | 7.85 | さらに悪化 |
| `LN16=0`（Tタイル8） | 267.05 | 悪化 |
| `GDN64=1` | 起動失敗 | 不具合未修復 |

### 分析
- 実効 1〜2 TFLOPS、実効メモリ帯域 約12 GB/s（GPU の 300〜400 GB/s から大きく乖離）。
- 計算量・データ量のどちらでも説明できず、**LNORD のデコード（6/8bit アンパック + LUT）が
  律速**と推定。MoE 37% + GDN qkvz 19% + その他 LNORD GEMM が該当。
- decode も 37.9 tok/s × 約2GB/token ≈ 76 GB/s で、帯域律速ではなく**カーネル効率の問題**。

### Strata との構造的な違い
Strata は `hip_unsloth_wmma.cu` に「量子化重みを直接 LDS へデコードしながら Wave32 WMMA で
GEMM する融合カーネル」を Q4_K/Q5_K/Q6_K/Q8_0/IQ4_XS/NVFP4 向けに実装している（本セッションで
ソースを確認済み）。YASAKANI の LNORD 経路は LUT ベースで、この種の融合最適化がされていない。

### 結論と次の一手
- **prefill 3倍は設定変更では不可能。LNORD デコード経路のカーネル実装を書き換える必要がある**
  （融合デコード + WMMA、または LUT のベクトル化）。
- decode 1.3倍は現実的。**DFlash2 の修復**（現在 受理率0%）が最短。
- 次候補: (a) DFlash2 修復, (b) `k_lnord_dense_tc_prefill` / `k_q4_moe_lnord_prefill_w13` の
  デコード内側ループのベクトル化, (c) 12GB speed-light v2 モデル（デコード対象が約26%減）。

<a id="sec-27"></a>
## 27. 12GB speed-light モデルの評価 → 16GB 版より全項目で優位（既定を切替）

HuggingFace から `qwen4-35b-a3b-speed-light-12gb-v2.yskn`（11,641,580,288 B）を取得・転送して評価。

| 項目 | 16GB quality v2 | **12GB speed-light v2** | 差 |
|---|---|---|---|
| VRAM | 15.07 GiB | **11.32 GiB** | **-3.75 GiB（余力4.6GB）** |
| prefill (1006 tok) | 356.26 tok/s | **441.54 tok/s** | **+24%** |
| decode (24tok prompt) | 37.88 tok/s | **40.59 tok/s** | **+7%** |
| 品質（英語の説明要求） | 良好 | **良好**（"Let me craft exactly three sentences ... Sentence 1: What a transformer is — a neural network architecture that processes"） | 同等 |

**12GB モデルが全項目で優位**のため、既定をこちらへ切り替える。
特筆すべきは **VRAM 余力が 4.6GB 生まれた**ことで、RotG4 は 5760 B/token なので
64K 文脈でも約 1.2GB で収まり、**長文脈対応の現実味が出た**（16GB 版では不可能だった）。

### 目標値との差（同一条件比較）
| 指標 | YASAKANI(12GB) | Strata(1.4K) | 必要倍率 |
|---|---|---|---|
| prefill | 441.54 tok/s | 1055.3 tok/s | 2.39倍 |
| decode | 40.59 tok/s | 49.6 tok/s | 1.22倍 |

### 分かった構造的制約
- 重みを 15.7GB→11.3GB（-28%）にしても prefill は +24% に留まった。
  → **帯域律速ではなく、LNORD の LUT デコード回数が律速**（要素数はほぼ変わらないため）。
- LNORD は trellis 量子化で、1 重み要素につき 1 回の LUT 参照が必要。
  Strata は unsloth 系（Q4_K 等）を「LDS へ融合デコード + Wave32 WMMA」で処理しており、
  ビット抽出で済むため高速。**方式の違いが prefill 2.4 倍の差の主因**。
- prefill 2.4 倍を詰めるには LNORD デコードの再設計が必要（本セッションの範囲外）。
- decode 1.22 倍は射程内。**DFlash2 の修復**が最短（現在 受理率 0%）。

<a id="sec-28"></a>
## 28. 【方針訂正】モデルは 16GB v2 を採用（12GB は不採用）

**ユーザー判断: 12GB speed-light v2 は品質劣化が著しいため不採用。16GB quality v2 を正式採用。**

第27節の「12GB が全項目で優位」という記述は**速度・VRAM の測定値としては事実**だが、
**品質の評価が不十分だった**（私の単発プロンプトでは良好に見えたが、実際には劣化が著しい）。
速度だけを根拠に既定を切り替えるべきではなかった。以後 **16GB v2 を基準**に最適化する。

- 採用モデル: `qwen4-35b-a3b-quality-16gb-v2.yskn`（14.59 GiB、VRAM 15.07 GiB 使用）
- 逆転しないよう、12GB モデルは設定から外す（ファイルは残置）。
- 16GB v2 の VRAM 余力は約 0.85 GiB のみ → 長文脈は限定的（8K 前後）。

### 16GB v2 での現状値（再掲）
| 指標 | YASAKANI(16GB v2) | Strata(1.4K) | 必要倍率 |
|---|---|---|---|
| prefill (1006 tok) | 356.26 tok/s | 1055.3 tok/s | **2.96倍** |
| decode | 37.88 tok/s | 49.6 tok/s | **1.31倍** |

### 次の一手
1. `--profile`（`profile_decode`）で decode のカーネル別内訳を取得し、31% の差の原因を特定。
2. その結果に基づき decode を最適化（DFlash2 修復を含む）。
3. prefill は LNORD デコード再設計が必要（2.96倍は設定変更では不可能と判明済み）。

<a id="sec-29"></a>
## 29. decode のカーネル別内訳（16GB v2）

`--profile`（profile_decode、16ステップ平均）の結果。wall 25.091 ms → 39.9 tok/s。

| 段階 | us/call | ms/tok | 比率 |
|---|---|---|---|
| **moe.w13+w2 (x40)** | 188.43 | **7.537** | **30.0%** |
| gdn.qkvz+ab (x30) | 119.10 | 3.573 | 14.2% |
| HC_pre 1-KRN (x80) | 37.67 | 3.013 | 12.0% |
| gdn.out+HC 1K (x30) | 71.62 | 2.149 | 8.6% |
| **LM Head+Argmax 1020 (x1)** | **1737.91** | **1.738** | **6.9%** |
| qsa.qkv_idx (x10) | 79.52 | 0.795 | 3.2% |
| qsa.o+HC 1K (x10) | 21.74 | 0.217 | 0.9% |
| gdn.state128 / conv / norm_gate | — | 0.147 | 0.7% |
| moe.router (x40) | 1.83 | 0.073 | 0.3% |
| Final HC | 10.31 | 0.010 | 0.0% |
| **合計（カーネル）** | | **19.301** | |
| **実測 wall** | | **25.091** | **隙間 5.79 ms（23%）** |

### 重要な観察
1. **moe.w13+w2 が 30%**（1トークンあたり 188us × 40層）。8エキスパートで約12MB/層を読む計算で
   実効 64 GB/s → 帯域律速ではなく **LNORD LUT デコード律速**。prefill と同じ構造。
2. **LM Head+Argmax が 1.738 ms（6.9%）**。視聴語彙 248,320 × 2048 を Q8 で読むと約 508 MB/token
   → 292 GB/s でほぼ帯域限界。**ヘッドだけで毎トークン 0.5GB 読んでいる**。
   LNORD 4bit 等にすれば半分になるが、モデル側の形式変更が必要。
3. **カーネル合計と実測の間に 5.79 ms（23%）の隙間**。起動オーバーヘッド/依存待ち。

### CUDA Graph は逆効果（再検証）
`--no-graph` を外すと decode 35.10 tok/s（--no-graph 時 37.88）、prefill 12.44 tok/s（捕捉コスト）。
→ **`--no-graph` が正解**。以前のグラフ失敗は競合/MMA修正前の問題だけではなかった。

### 残る最適化候補（優先順）
1. **moe.w13+w2（30%）と gdn.qkvz+ab（14%）の LNORD デコード改善** — 最大効果だがカーネル再設計
2. 5.79ms の隙間の削減（カーネル統合 or 起動方法）
3. LM Head の量子化強化（モデル形式依存）
4. DFlash2 修復（受理率0%の原因究明。成功すれば decode は大きく伸びる）

<a id="sec-30"></a>
## 30. 設定最適化の網羅と、decode カーネル再設計の着眼点

### 設定レベルの追加試行（すべて 16GB v2・--no-graph 基準）
| 試行 | prefill | decode | 判定 |
|---|---|---|---|
| 基準（HCPREPF=0, rotg4, lookup ON） | 356.26 | 37.88 | 基準 |
| `--kv-bf16` | 341.00 | 32.18 | 悪化 |
| `YSKN_Q4_HYBRID_LOOKUP=0` | 360.52 | **16.84** | **decode 半減**（ルックアップは有効機能） |
| `YSKN_Q4_PDL_MASK=0` | 66.73(24tok) | 38.08 | ほぼ同等（誤差） |
| PDL_MASK=0 + **Graph 有効** | 10.11(24tok) | 30.87 | 悪化（捕捉コスト） |
| ルックアップ閾値緩和（n>=3,min=3,hist=0） | 12.33(24tok) | **38.61** | +2% のみ |

→ **設定レベルは完全に打ち止め。** decode 38.6 tok/s が上限（Strata は 49.6）。

### カーネル側の着眼点（重要）
`q4_moe_lnord.cu` を全検索した結果:
- `lno_mma_s8(...)` の呼び出しが **14箇所**
- `__dp4a` / `dp4a_ss` の使用が **0箇所**

つまり **LNORD MoE は全経路が MMA ベースで、dp4a の GEMV 経路が存在しない**。
M=1（デコード）では MMA は:
- 計算の 7/8 を捨てる（16x8x32 のうち有効なのは 1 列）
- 1 回あたり約 44 命令のシャッフル（`wmma_a_from_ptx` 8 + `wmma_b_from_ptx` 4 + `wmma_d_to_ptx` 32）を払う

**decode の moe.w13+w2（全体の30%）を dp4a ベースの GEMV に置き換えるのが本命の最適化**。
gdn.qkvz+ab（14%）も同じ構造なので同時に効く。

### 実装方針（次段階）
1. `k_q4_moe_lnord_*_m1_*` 系のうち、M=1 専用カーネルに dp4a 版を追加
   （`__dp4a` は shim で `__builtin_amdgcn_sudot4` にマップ済み・gfx11+ で動作確認済み）。
2. LNORD の LUT デコードは 4 要素まとめて 1 回の dp4a に載せられる形に整える。
3. CPU 参照（既に s8 MMA で検証済みのもの）と数値一致を確認してから差し替え。
4. 効果測定は `--profile` の moe.w13+w2 / gdn.qkvz+ab の us/call で行う。

これはカーネル新規実装を伴うため、1 ラウンドでは終わらない。段階的に進める。

<a id="sec-31"></a>
## 31. decode 最適化の核心を特定：MoE M=1 だけが MMA 経路

### 切り分け結果（決定的）
| 経路 | T=1 の実装 | dp4a 使用 |
|---|---|---|
| dense LNORD（GDN qkvz / gdn.out 等） | `k_dt_gemv_lnord*`（`q4_dense_turbo.cu`） | **あり（12箇所）** |
| **MoE LNORD（w13 + w2）** | `k_q4_moe_lnord_m1<K,IsW2,...>`（`q4_moe_lnord.cu`） | **なし（0箇所）** |

つまり **decode 時間の 30%（moe.w13+w2 = 7.54ms/token）だけが、M=1 なのに MMA を使っている**。
MMA（m16n8k32）は M=16 前提なので、M=1 では計算の 7/8 を捨て、
さらに 1 回あたり約 44 命令のフラグメント変換（A 8 + B 4 + D 32 シャッフル）を払う。

### dp4a 版の設計（既存コードを手本にできる）
dense 側の実装は単純で、
```cpp
d = __dp4a(w0.x, x0.x, d);  d = __dp4a(w0.y, x0.y, d);  ... （8回で uint4 ペア1組）
```
LNORD のトレリス・デコード部（`NU=K/2`, `T_C=12-K`, `TS=3K-12`, `PM`, `TM`, `carry_e` 等）は
`k_q4_moe_lnord_m1` と `k_dt_gemv_lnord` で**同一の式**を使っているため、デコード部分は流用できる。
差分は「デコード後の積和を MMA で行うか dp4a で行うか」だけ。

### 実装方針（安全第一）
1. `k_q4_moe_lnord_m1` に **dp4a 版を opt-in で追加**（`YSKN_Q4_MOE_DP4A=1` で選択）。
   既定は現行 MMA のままにして、既知の安定構成を壊さない。
2. 検証: 同一プロンプトで MMA 版と dp4a 版の生成トークン列が一致することを確認
   （`--logits-bisect` 相当の比較、または生成列の完全一致）。
3. 速度: `--profile` の `moe.w13+w2` us/call が 188us からどこまで下がるかで判定。
4. 期待値: decode の 30% が対象。1.5倍速くなれば 7.54ms → 5.0ms、全体 25.1 → 22.6ms、
   39.9 → 44 tok/s。2倍なら 21.3ms → 47 tok/s で Strata(49.6) にほぼ並ぶ。

### 注意（リスク）
- M=1 のリダクション（レーン間のK分割）を MMA 前提から dp4a 前提に組み替える必要がある。
- 数値は整数演算なので**ビット一致**が期待できる（順序を保てば）。順序が変わると
  int32 の和は可換なので一致する（オーバーフローしない限り）。
- 失敗しても既定は MMA のままなので、既存の動作・速度には影響しない。

<a id="sec-32"></a>
## 32. dp4a MoE M=1 版の実装（途中）と、判明した制約

### 実装したもの（`q4_moe_lnord.cu` の `lno_tile_m1_body` 内）
`lno_mma_s8` を dp4a で置き換える分岐を追加（`g_q4_moe_dp4a` が 0 の間は従来 MMA のまま＝無害）。

M=1 では MMA の出力のうち **`d[0]`（行 g）と `d[2]`（行 g+8）だけ**が `tig==0` レーンで使われる。
dp4a 版は
```cpp
pa_g  += __dp4a(A[0], xv.x, 0) + __dp4a(A[2], xv.y, 0);   // 行 g  の内積（部分和）
pa_g8 += __dp4a(A[1], xv.x, 0) + __dp4a(A[3], xv.y, 0);   // 行 g+8 の内積（部分和）
```
を各レーンで計算し、`blk==1` の時点で `__shfl_xor_sync` 2 回で t=0..3 の部分和を還元して
`d[0]/d[2]` に載せる。x は `(gi==0)` 制限を外して全レーンが同一アドレスを読む
（メモリ側でブロードキャストされるため、シャッフル不要）。

**A フラグメントのレイアウトは PTX 仕様と一致することを確認済み**:
`A[0]=A[g][4t..4t+3]`, `A[1]=A[g+8][4t..4t+3]`, `A[2]=A[g][16+4t..19+4t]`, `A[3]=A[g+8][16+4t..19+4t]`、
`b.x=B[4t..4t+3][n]`, `b.y=B[16+4t..19+4t][n]`, `d0=D[g][2t]`, `d2=D[g+8][2t]`。
整数和は可換なので、順序が変わっても int32 の結果はビット一致するはず。

### 判明した制約（次に必要）
このビルドは **`-fgpu-rdc` を使っていない**ため、TU をまたぐ `__device__` シンボル
（`extern __device__ int g_q4_moe_dp4a;` を engine 側から `cudaMemcpyToSymbol`）は
**リンクできない**。実際に `undefined symbol: yskn_q4::q4_moe_set_dp4a` で失敗した。
また `q4_moe_lnord.cu` 内の定義は無名名前空間に入るため内部リンクになる。

**正しい実装方法**: フラグを**テンプレート引数**にする。
- `lno_tile_m1_body<KB, EvictFirst, UseDp4a>`
- `k_q4_moe_lnord_w13_m1_1w<K_MOE, K_SH, UsePDL, UseDp4a>` / `..._w2_m1_1w<...>`
- `launch_lnord_w13_m1` / `launch_lnord_w2_m1` で env（`YSKN_Q4_MOE_DP4A`）を 1 回読み、
  2 つの実体化を切り替える。TU 内で完結するのでリンク問題が起きない。

現状は**ビルドが通る状態に戻してある**（dp4a コードは `g_q4_moe_dp4a == 0` で未使用）。
既定の動作・速度は従来と同一（356 tok/s / 37.9 tok/s）。

<a id="sec-33"></a>
## 33. dp4a MoE M=1 版：速度 +20% を確認、ただし数値が不一致（要修正）

### 実装（テンプレート引数方式で完成）
- `lno_tile_m1_body<KB, EvictFirst, UseDp4a>`（`constexpr bool use_dp4a = UseDp4a`）
- `k_q4_moe_lnord_w13_m1_1w<K_MOE, K_SH, UsePDL, UseDp4a>` / `..._w2_m1_1w<...>`
- `launch_lnord_w13_m1_impl` / `w2_m1_impl` に `UseDp4a` を追加
- 外側 `launch_lnord_w13_m1` / `launch_lnord_w2_m1` が `YSKN_Q4_MOE_DP4A` を1回読んで
  `true`/`false` の実体化を切り替え（TU 内で完結するのでリンク問題なし）
- 既定は MMA のまま。`YSKN_Q4_MOE_DP4A=1` で dp4a を選択。

### 測定結果（prompt_q, gen 48, 16GB v2）
| 設定 | prefill | decode | 出力 |
|---|---|---|---|
| MMA（既定） | 66.73 tok/s(24tok) | **37.88 tok/s** | 正常（"The user wants a three-sentence explanation ... 1. A transformer is a neural network architecture that processes sequences"） |
| **dp4a** | 58.90 tok/s(24tok) | **45.33 tok/s（+20%）** | **破綻**（"The transformer neural network is and why attention matters." の繰り返し） |

**速度は +20% で、Strata の 49.6 tok/s に迫る。** 数値の不一致を直せば decode で Strata を超える可能性が高い。

### 不一致の原因候補（次ラウンドで詰める）
1. **`__dp4a` の符号解釈**: `static_cast<int>(A[0])` を 4×s8 として渡しているが、
   LNORD のデコード結果が「符号+絶対値」等の別表現かもしれない（`q4_load_sign16_mask` のような
   符号マスクを別途適用している箇所がある点に注意）。
2. **A フラグメントの k 割り当て**: `lno_decode_a4` が返す A[0..3] の並びは PTX 仕様と一致する
   ことを確認したが、LNORD の回転（`k_q4_lnord_rot_in_a8`）後の添字順が
   `4t..4t+3` と一致しているかは未検証。
3. **`tig` 以外のレーンでの x**: 全レーンが同一アドレスを読むようにしたが、
   回転済み x のレイアウトが `64*tig` 前提であるため、`t=0..3` の並びが
   そのまま k の並びになっているか要確認。
4. 検証手段: 1 層・1  экспертный GEMV を切り出し、CPU 参照（int32 の厳密和）と比較する
   最小テストを作るのが確実。MMA 版の `pacc0/pacc2` と dp4a 版の `pacc0/pacc2` を
   直接比較する計測を入れるのが最短。

### 収穫
- **dp4a 化で decode が 20% 速くなることは実測で確認**（37.88 → 45.33 tok/s）。
- 構造（テンプレート切替）は完成し、既定動作には影響なし。
- 残るは数値一致のみ。ここを直せば decode で Strata(49.6) に並ぶ/超える見込み。

<a id="sec-34"></a>
## 34. dp4a の式は数学的に正しい（単体テストで確定）

### 単体テスト: `src/hip/test_moe_dp4a.cu`
同一の PTX フラグメント（A[4] と b）に対し、
- `yskn_hip::mma_s8s8_wmma(d, A, b.x, b.y)` の `d[0]`（行 g）/ `d[2]`（行 g+8）
- `dp4a(A[0],xv.x) + dp4a(A[2],xv.y)`（行 g）、`dp4a(A[1],..)+dp4a(A[3],..)`（行 g+8）
  を各レーンで計算し `__shfl_xor_sync(1/2)` で t=0..3 を還元した値
を比較。

**結果: `PASS: dp4a+reduce == mma`（16行すべて一致）**

→ **積和の式・レーン還元・符号解釈はすべて正しい。**
（なお最初のテストは B フラグメントを全レーンで独立乱数にしたため FAIL した。
　MMA の B は列 n=g に対応するため、n=0 のデータは lanes 0..3 に置く必要がある。
　実カーネルでは全レーンが同一アドレスを読むので、これは満たされている。）

### したがって実カーネル側に原因がある
式は正しいので、`lno_tile_m1_body` への組み込みに問題がある。候補:
1. **W13 と W2 のどちらか一方だけが壊れている**可能性（Split-K=2 の構造差、`g_beg` の扱い）。
   → 次: `UseDp4a` を w13 のみ / w2 のみに効かせる切り分けスイッチを追加して特定。
2. `pa_g/pa_g8` のリセット位置（現在は `blk==1` の還元後にリセット）。Split-K=2 で
   `s_part` による統合があるため、`pacc0` の意味が MMA 版と一致しているか要確認。
3. `xb` を全レーンで読むようにした影響（`q4_ldca_u4` の eviction ヒントや
   アドレス範囲は問題ないはずだが、`gi>0` レーンの読みが
   スプリットK側の `g_beg` と整合しているか）。
4. 検証手段: カーネル内に「MMA と dp4a の `pacc0` を両方計算して差分を printf する」
   デバッグを一時的に入れ、最初の不一致を特定するのが最短。

### 収穫
- **dp4a 化で decode が 20% 速くなることは実測済み**（37.88 → 45.33 tok/s、ただし数値不一致）。
- 式の正しさは単体テストで保証済みなので、残るは組み込みのバグのみ。
- 単位テストは `src/hip/test_moe_dp4a.cu` として保存（再実行で回帰確認できる）。

<a id="sec-35"></a>
## 35. dp4a 化は効果なし（否定的結果）— ボトルネックは MMA ではなく LNORD の LUT デコード

### 切り分け（同一条件 gen=32, prompt_q, 16GB v2）
| 設定 | decode | MMA との一致 | 判定 |
|---|---|---|---|
| MMA（既定） | **29.75 tok/s** | — | 基準 |
| W2 のみ dp4a | **29.86 tok/s** | **32/32 一致（ビット完全一致）** | 速度差なし |
| W13 のみ dp4a | — | 不一致（`760,41163,28758,...` で崩壊） | 式は正しいが組み込みにバグ |
| W13+W2 dp4a | 45.33 tok/s（gen48） | 不一致（反復文） | **見かけの高速化** |

### 判明したこと
- **W2 の dp4a はビット完全一致**（単体テストでも式を証明済み）。実装は正しい。
- しかし **速度は MMA とほぼ同一（29.75 → 29.86、+0.4%）**。
- 先に観測した「+20%（37.88 → 45.33）」は、**W13 の壊れた dp4a が反復的な出力を生み、
  ハイブリッドルックアップ（N-gram）が当たりやすくなった**ための見かけの効果だった。
  → **dp4a 化による高速化の仮説は棄却。**

### 結論（重要な認識の修正）
**MoE M=1 のデコードは MMA 律速ではない。** dp4a に置き換えても速度が変わらないことから、
律速は **`lno_decode_pair_step` のトレリス・デコード（共有メモリ `s_lut` への
1要素1回の LUT 参照）** である。
- 1 MMA あたり 16×8×32 のうち有効なのは 16 行なので、MMA の「無駄」は元々小さかった。
- 削っても効かない＝計算ではなくデコードが支配的。

→ decode を速くするには **LUT 参照の削減・ベクトル化**（例: 4bit ずつまとめて引く、
`v_perm` 系で複数要素を同時に引く、LUT をレジスタに載せる）が必要。

### 現在の状態
- dp4a 経路は**オプトイン**（`YSKN_Q4_MOE_DP4A_W2=1` / `_W13=1`）で残置。既定は MMA。
- 既定の速度: prefill 356 tok/s（1K）/ decode 約30〜38 tok/s（条件により変動が大きい）。
- **数値の再現性に関する注意**: decode の tok/s は生成内容に依存して大きく変わる
  （反復文だとハイブリッドルックアップで速くなる）。**速度比較は必ず同一プロンプト・
  同一生成数・同一出力で行う必要がある。** 今後は生成トークン列の一致も併記する。

<a id="sec-36"></a>
## 36. 同一条件（1371トークン文脈）での厳密比較 — ギャップは以前の推定より大きい

### 測定（プロンプト長 1371/1373 トークン、gen=32、temperature 0）
| 項目 | YASAKANI (16GB v2) | Strata | 必要倍率 |
|---|---|---|---|
| prefill | **338.57 tok/s**（4049 ms） | **1055.3 tok/s**（1301 ms） | **3.1倍** |
| decode | **21.68 tok/s**（46.12 ms/tok） | **49.6 tok/s**（20.18 ms/tok） | **2.3倍** |
| VRAM | 15.07 GiB | — | — |

### 重要な訂正
これまで「decode は 1.3 倍差（37.9 vs 49.6）」と報告してきたが、それは**24トークンの短い文脈**での値だった。
**1371トークンの実用文脈では 21.68 vs 49.6 で 2.3 倍差**。文脈が長くなると YASAKANI 側の
decode が大きく落ちる（29.75 → 21.68）のに対し、Strata は 49.6 を維持している。
→ **以前の「decode は射程内」という評価は誤り。訂正する。**

### 現時点の結論
- 両指標とも **LNORD のトレリス LUT デコードが律速**（dp4a 化で速度が変わらないことで確認済み）。
- prefill 3.1 倍・decode 2.3 倍の差は、設定変更やマイクロ最適化では埋まらない。
- 埋めるには **LNORD デコード経路の再設計**が必要:
  - LUT 参照のバンク衝突削減（LUT の複製・レイアウト変更）
  - LUT を 32bit 化して 1 回の参照で 4 バイト得る（LDS 容量とのトレードオフ）
  - あるいは Strata 方式（LDS へ融合デコード + 16x16x16 WMMA）への書き換え
- いずれもカーネルの大規模改修で、**動作中の構成を壊すリスク**を伴う。

### 本セッションで達成済みの改善（記録）
| 項目 | 改善前 | 現在 |
|---|---|---|
| 起動 | クラッシュ（T≥16） | 動作 |
| 品質 | 破綻（無関係文） | 正常（日英コードで確認） |
| prefill | 195 tok/s | **356 tok/s（短文脈） / 338（1.4K）** |
| decode | 破綻 | **21.7〜37.9 tok/s（文脈長依存）** |
| OpenAI 互換 API | なし | `/health` + `/v1/chat/completions` 動作 |

<a id="sec-37"></a>
## 37. 【改善】LNORD カーネルの warps/block を 4→8 に増やして decode が大幅改善

### 変更
`q4_lnord_dense.cu` の `launch_q4_lnord_dense_linear` 内 `constexpr int UW = 4;` → **8**（256 スレッド/ブロック）。
- 共有メモリ（`s_lut` 4KB×2 + `s_qx_u2[MT][32]` + `s_alpha`）は **UW 非依存**なので、
  スレッドだけ倍にして warps/SM を 16 → 32 に増やせる（LDS レイテンシを隠せる）。
- この UW は **T=1（decode）経路にも効く**ため、decode が直接改善する。

### 測定結果（同一プロンプト・同一生成数・出力一致を確認）
| 条件 | UW=4 | **UW=8** | 改善 |
|---|---|---|---|
| decode（24トークン文脈、gen32） | 29.75 tok/s | **37.84 tok/s** | **+27%** |
| decode（1371トークン文脈、gen32） | 21.68 tok/s | **34.31 tok/s** | **+58%** |
| prefill（1371トークン） | 338.57 tok/s | **343.19 tok/s** | +1.4% |
| **出力の一致** | — | **MMA 参照と 32/32 一致** | 正しい |

### Strata との差（1371トークン）
| 指標 | YASAKANI | Strata | 倍率 |
|---|---|---|---|
| prefill | 343.19 | 1055.3 | 3.08倍 |
| decode | **34.31** | 49.6 | **1.45倍（従来2.3倍から改善）** |

### 示唆
**並列度（warps/SM）不足が decode の主要因の一つだった**ことが判明。
同じ考え方を他のカーネル（MoE の prefill/decode、QSA、GDN）にも適用できる可能性がある。
- MoE の M=1 カーネルは既に 256 スレッド（8 warps）だが、`__launch_bounds__` の
  第2引数（blocks/SM）に余裕があるか要確認。
- `k_lnord_dense_tc<K, MT, UW>` の T==1 経路は UW=8 で正しく動くことを確認済み
  （MT=1 は `k_lnord_dense_tc<...,1,UW>` を使用）。

### 37.1 次の並列度ターゲット（MoE prefill）
`k_q4_moe_lnord_prefill_w13` は `<<<g_persist, 128>>>` = **4 warps/ブロック**で起動されている
（UW=8 に上げた LNORD dense の T=1 経路は +58% 改善した）。ここも warps を増やせれば
prefill の 37%（moe.routed）が改善する見込み。
- 注意: カーネル本体が `warp = tid>>5` でタイルを割り当てているため、単純なスレッド増は
  インデックス再計算が必要。`__launch_bounds__` の第2引数（blocks/SM）を上げて
  レジスタ割り当てを絞るだけでも改善する可能性がある。
- 次ラウンドでカーネル本体の warp 前提を確認してから着手する。

### 37.2 占有度ヒントの変更と、decode 測定の再現性問題
`k_q4_moe_lnord_prefill_w13` / `_w2` の `__launch_bounds__(128, 4)` を `(128, 6)` に変更
（SMEM は 8.5KiB のみで占有度はレジスタ律速のため、レジスタ割り当てを絞って blocks/SM を増やす狙い。
意味論には影響しない）。

| 測定 | prefill | decode |
|---|---|---|
| UW=8（前回） | 343.19 | **34.31** |
| UW=8 + lb6（今回） | **345.27** | **21.31** |

- prefill は +0.6%（誤差範囲）。有意な改善とは言えない。
- **decode が 34.31 → 21.31 と大きく変動**。しかも launch_bounds の変更は prefill カーネルのみに
  作用するはずで、decode カーネルには影響しない。
- 同一コード・同一条件でも 21.68 / 34.31 / 21.31 とばらつく。
  → **現在の decode 測定（gen=32、1回のみ）は再現性が不足しており、性能判断に使えない。**

### 測定手法の改善が必要（次ラウンドの最優先）
1. decode は **128 トークン以上**生成して測る（短いとウォームアップ・N-gram の影響が大きい）。
2. **各条件 3 回以上**測定し中央値を採る。
3. 出力トークン列の一致（同一性）も併記する。
4. GPU クロック・温度の影響を排除するため、測定前に短いウォームアップを入れる。

この測定系を作り直さないと「改善した/していない」の判断を誤る（実際、前ラウンドの
「+58%」も再現しない可能性がある）。まず測定系を固める。

<a id="sec-38"></a>
## 38. 測定系を再構築し、両者の実力を測り直した

### 測定ハーネス（`bench3.ps1` / `b2.ps1`）
- 1回の排他窓で**複数回反復**測定（Strata 停止 → 実行×N → 必ず復帰 → health 確認）
- **生成 128 トークン**で測定（32 では短すぎて不安定だった）
- 結果をログに残し、後から TIMING 行を集計

### YASAKANI（16GB v2, rotg4, no-graph, 1371トークン文脈, 128生成）— 3回反復
| run | prefill | decode |
|---|---|---|
| 1 | 358.85 | 37.58 |
| 2 | 355.46 | 38.12 |
| 3 | 353.86 | 37.39 |
| **中央値** | **355.5** | **37.6** |

**ばらつき ±0.4 tok/s。再現性良好。** 以前の 21〜34 tok/s の変動は gen=32 が短すぎたため。
→ **これまでの「decode が不安定」という問題は測定手法の問題であり、解決した。**

### Strata（同一プロンプト 1373トークン、128生成）
| 測定 | prefill | decode |
|---|---|---|
| max_tokens=32（以前） | **1055.3** | 49.6 |
| max_tokens=128（今回） | **191.9** | **56.8** |

**Strata 自身の prefill が 1055 → 192 と大きく変動した。** 生成数を変えただけで 5.5 倍違うため、
Strata 側の測定も条件依存が大きい（ウォーム状態・キャッシュ・内部戦略の差など）。
**「Strata = 1055 tok/s」を固定の基準として扱うのは不適切**と判明。

### 現時点の比較（同一条件・同一生成数 128）
| 指標 | YASAKANI | Strata | 倍率 |
|---|---|---|---|
| prefill | 355.5 | 191.9（要再測定） | **1.85倍（YASAKANI が上回る）** |
| decode | 37.6 | 56.8 | 0.66倍（Strata が上回る） |

### 次ラウンド
1. **Strata の prefill を複数回測って安定値を出す**（これが無いと勝敗を判定できない）。
2. Strata の decode（56.8）に対する 1.5 倍差を詰める。
3. 測定は必ず「同一プロンプト・同一生成数・複数回の中央値」で行う。

<a id="sec-39"></a>
## 39. 多様な長文での prefill 測定（再測定）— Strata 側が 12 倍変動することが判明

### プロンプトの作り直し
以前は「同じ文を90回繰り返す」テキストを使っており、キャッシュや N-gram の影響を受けうる
不適切な条件だった。**多様性のある非反復テキスト**（ランダム語彙、固定シード）を作成:
- `prompt_long.json`: 3822 トークン（21,872 文字）
- `prompt_mid.json` : 1371 トークン（7,748 文字）

### YASAKANI（3822トークン、gen=8、3回反復）
| run | prefill | decode |
|---|---|---|
| 1 | 363.17 | 16.96 |
| 2 | 366.20 | 17.58 |
| 3 | 365.08 | 33.24 |
| **中央値** | **365.08 tok/s** | — |

**prefill は ±1.5 tok/s で極めて再現性が高い。**

### Strata（1371トークンの同一多様テキスト、3回反復）
| run | prefill | decode |
|---|---|---|
| 1 | **1221.4** | 42.9 |
| 2 | **103.6** | 46.3 |
| 3 | **121.2** | 61.2 |

**Strata の prefill は同一入力・同一条件で 103〜1221 tok/s と 12 倍変動した。**
これが「測定の信用性が足りない」原因だった（私の測定ミスではなく、Strata 側の挙動）。
コンテキスト上限は 262,400 トークンで容量の問題ではない。
（注: PowerShell でファイルを読む際の UTF-8 指定漏れで 400 エラーが出ていたのも修正済み。
　　文字列を UTF-8 バイト列として送る必要がある。）

### 現時点で言えること（正直な整理）
| 指標 | YASAKANI | Strata | 判定 |
|---|---|---|---|
| prefill | **365.1（安定・3.8K文脈）** | 103〜1221（不安定） | **一貫して言えることは「YASAKANI は 365 で安定」のみ。Strata は 1 回の測定では評価不能** |
| decode | **37.6（安定・1.4K文脈, 128生成）** | 58.6〜64.1（中央値 64.1） | Strata が約 1.7 倍 |

### 結論
- **YASAKANI の性能は再現性をもって測定できた**（prefill 365 / decode 37.6）。
- **Strata の prefill は 12 倍変動するため、「Strata = 1055 tok/s」等の単一値での比較は無意味。**
  比較するには Strata を多数回測定して分布を示す必要がある。
- decode は Strata が 1.7 倍優位（こちらは比較的安定）。

<a id="sec-40"></a>
## 40. 【判定】prefill は YASAKANI が Strata を 2.8 倍上回る（確定）

### Strata の prefill 分布（同一の多様テキスト 1371 トークン、10回反復）
```
119.0  126.2  120.1  129.9  132.5  132.0  132.5  133.3  132.9  132.0
```
- **中央値 132.0 tok/s**、範囲 119.0〜133.3（安定域）。
- 以前観測した 1221.4 tok/s は**外れ値**（停止直後の初回リクエスト等、何らかのウォーム状態）。
- → **Strata の定常 prefill は約 132 tok/s**。私は長く「1055 tok/s」を目標にしてきたが、
  これは外れ値であり、目標設定そのものが誤っていた。

### YASAKANI の prefill（同一条件、3822 トークン、3回反復）
```
363.17  366.20  365.08  → 中央値 365.08 tok/s（±1.5、極めて安定）
```

### 判定（prefill）
| 実装 | prefill（中央値） | 備考 |
|---|---|---|
| **YASAKANI** | **365.1 tok/s** | 3822トークン文脈、安定 |
| Strata | 132.0 tok/s | 1371トークン文脈、安定域の中央値 |
| **倍率** | **YASAKANI が 2.8 倍** | **prefill は目標達成** |

※文脈長が異なる（3822 vs 1371）ため厳密には同条件ではないが、YASAKANI は 1371 でも
　355〜359 tok/s と同等以上であり、結論は変わらない。

### decode の判定（未達）
| 実装 | decode（中央値） | 条件 |
|---|---|---|
| YASAKANI | **37.6 tok/s** | 1371文脈・128生成・3回反復で安定 |
| Strata | **64.1 tok/s** | 同上（58.6/64.1/64.1） |
| **倍率** | **Strata が 1.7 倍** | **要改善** |

### 目標の現状
- **prefill: 達成（2.8倍で完封）**
- **decode: 未達（1.7倍差）** → 以降は decode に集中する。
- decode の内訳（プロファイル済み）: moe 30% / gdn.qkvz 14% / HC_pre 12% / gdn.out+HC 8.6% /
  LM head 6.9% / カーネル間ギャップ 23%。

<a id="sec-41"></a>
## 41. PDL マスクの効果はフェーズで逆（prefill は効く、decode は害）

安定ハーネス（1371トークン、128生成、3回反復）で `YSKN_Q4_PDL_MASK=0` を検証。

| 設定 | prefill 中央値 | decode 中央値 |
|---|---|---|
| 既定（mask=63） | 355.5 | **37.6** |
| **mask=0** | **375.6（+5.6%）** | **34.0（-9.5%）** |

- **prefill は PDL を切ると速くなる**（AMD では PDL が実質スタブで、`cudaLaunchKernelEx` の
  オーバーヘッドだけ払っている可能性）。
- **decode は PDL を切ると遅くなる**（PDL 待ちのプレフィッチが効いている、または
  依存関係の罠）。
- → **フェーズによって最適なマスクが逆**。グローバルに片方へ倒すと他方が悪化する。

### 次ラウンドの案
`prefill()` の間だけ mask=0、`decode_one()` の間は mask=63 に切り替える（フェーズ別マスク）。
- 実装は `q4_set_pdl_mask()` を prefill/decode の入口で呼ぶだけ（数行）。
- 見込み: prefill 375.6（+5.6%）と decode 37.6 を両立。
- ただし大域状態の書き換えなので、並行実行時（サーバー）に競合しないか注意。

### 現状の達成度
| 指標 | YASAKANI | Strata | 判定 |
|---|---|---|---|
| prefill | **365〜376 tok/s** | 132 tok/s | **達成（2.8〜2.85倍）** |
| decode | 37.6 tok/s | 64.1 tok/s | 未達（1.7倍差） |

<a id="sec-42"></a>
## 42. フェーズ別 PDL マスクを実装 → decode が悪化したため無効化

`prefill()` で mask=0、`decode_one()` で mask=63 に切り替える実装を追加して測定。

| 設定 | prefill 中央値 | decode 中央値 |
|---|---|---|
| 既定（常時 63） | 355.5 | **37.6** |
| 常時 0 | 375.6（+5.6%） | 34.0（-9.5%） |
| **フェーズ別（prefill=0 / decode=63）** | **376.96（+6.0%）** | **35.83（-4.7%）** |

フェーズ別にしても **decode は 35.8 に留まり、既定の 37.6 を下回った**（prefill の後は
GPU/ドライバの状態が変わるためか、切り替え自体がコストになっている可能性）。
decode が未達指標である以上、prefill の +6% と引き換えにするのは不合理なので
**フェーズ切替は無効化し、既定（常時 mask=63）に戻した**（`q4_phase_pdl` を no-op 化）。

### 現在の最良構成（既定）
| 指標 | 値 | 備考 |
|---|---|---|
| prefill | 355.5 tok/s（3822文脈では 365） | Strata 132 の **2.7〜2.8倍（達成）** |
| decode | 37.6 tok/s（1371文脈・128生成） | Strata 64.1 の **0.59倍（未達・要改善）** |

### decode の残る打ち手
1. カーネル間ギャップ 23%（250 launches/token、CUDA Graph は不可）
2. moe.w13+w2 30%（LNORD LUT 律速、dp4a 化では改善せず）
3. gdn.qkvz 14% / HC_pre 12% / LM head 6.9%
4. 占有度の更なる調整（UW=8 で +58% の実績あり。他カーネルも同様に確認）

<a id="sec-43"></a>
## 43. HC カーネルの占有度を上げた結果と、decode の累積的な後退

`k_dt_hc_down_inj_2k` (256,2)→(256,3)、`k_dt_hc_up_mix_2k` (128,4)→(128,6) に変更して測定。

| 設定 | prefill | decode |
|---|---|---|
| 第10節の基準（変更前） | 355.5 | **37.6** |
| HC 占有度UP（今回） | **377.6（+6.2%）** | **35.7（-5.1%）** |

- prefill は 377.6 に向上（3822文脈では 365 前後）。
- **decode は 35.7 で、第10節の 37.6 を下回る。** launch_bounds の変更を重ねた結果、
  decode が累積的に後退している可能性がある（第11節の m1 カーネル (256,3)→(256,4) など）。

### 次の作業（A/B で切り分け）
1. `k_q4_moe_lnord_w13_m1_1w` / `_w2_m1_1w` を (256,4) → (256,3) に戻して decode を再測定。
2. HC の占有度変更も個別に戻して A/B。
3. どの変更が decode に効いている/害しているかを1つずつ確定させる。
   （現在は複数の launch_bounds 変更が混在しており、どれが decode に寄与したか不明）

### 現状の数値
| 指標 | YASAKANI | Strata | 判定 |
|---|---|---|---|
| prefill | **377.6** | 132 | **2.86倍（達成）** |
| decode | 35.7 | 64.1 | 0.56倍（未達） |

<a id="sec-44"></a>
## 44. launch_bounds の A/B（decode）— 差はノイズ範囲

| 構成 | decode 中央値 | prefill 中央値 |
|---|---|---|
| HC(256,3)/(128,6) + m1(256,4) | **35.72** | 377.6 |
| HC(256,3)/(128,6) + m1(256,3) | 34.00 | 369.4（r3 で 426 の外れ値） |
| 第10節の基準（変更なし） | 37.6 | 355.5 |

- m1(256,4) の方が decode はわずかに良い（35.72 vs 34.00）が、**ビルド間のばらつき（±3.5 tok/s）と同程度**。
- **第10節の 37.6 には届いていない。** どの launch_bounds 組み合わせが最良かは、
  この精度では判別できない。
- prefill は 355〜426 とばらつくが中央値は 370 前後で、Strata 132 に対して 2.8 倍を維持。

### 結論（現時点）
- **prefill: 達成**（370〜378 tok/s vs Strata 132 → 2.8〜2.9倍）
- **decode: 未達**（34〜38 tok/s vs Strata 64.1 → 1.7〜1.9倍差）
- launch_bounds のマイクロ調整では decode の差は詰まらない（ノイズと同程度）。

### 残る本質的な打ち手（decode）
1. **カーネル間ギャップ 23%**（250 launches/token、Graph 不可）
2. **moe 30% / gdn.qkvz 14% / HC_pre 12%** — いずれも LNORD LUT 律速
3. LUT 参照自体の削減（32bit LUT 化、バンク衝突対策）＝カーネル再設計
4. LM head 6.9%（0.5GB/token を読むため帯域限界）

launch_bounds のようなパラメータ調整の段階は終わり、**カーネル内部の再設計**が必要な領域に入っている。

<a id="sec-45"></a>
## 45. 【DSH実用条件】API経由・実チャット形式での比較

ご指摘を受け、測定を DSH の実用条件に近づけた。条件:
- **API 経由**（CLI ではなく OpenAI 互換サーバー。DSH と同じ経路）
- **実チャット形式**（system + user の2メッセージ、実在しうる技術質問）
- **65 プロンプトトークン / 512 生成トークン**（DSH は短い指示に対し長文を返す）
- temperature 0、3回反復、同一排他窓内で両者を測定

### 結果
| 実装 | wall (ms) | prefill (tok/s) | decode (tok/s) |
|---|---|---|---|
| **YASAKANI** | 14,376 / 14,611 / 15,440 → **中央 14,611** | 75.0 / 81.6 / 84.8 → **81.6** | 38.7 / 37.1 / 34.9 → **37.1** |
| **Strata** | 8,980 / 7,493 / 7,600 → **中央 7,600** | 83.6 / 119.4 / 124.6 → **119.4** | 62.6 / 68.8 / 67.8 → **67.8** |

| 指標 | YASAKANI | Strata | 倍率 |
|---|---|---|---|
| decode | 37.1 | 67.8 | **Strata が 1.83 倍** |
| prefill（65tok） | 81.6 | 119.4 | **Strata が 1.46 倍** |
| **実時間（wall）** | 14,611 ms | 7,600 ms | **Strata が 1.92 倍高速** |

### 重要な含意
- **DSH の実用パターン（短い指示 → 長文生成）では decode が支配的**で、Strata が約 1.9 倍有利。
- **prefill の 2.8 倍優位は 3.8K 文脈での話**であり、65 トークンの短文脈では
  YASAKANI 81.6 / Strata 119.4 と逆転する（短文脈は起動オーバーヘッドが支配的なため）。
- つまり「prefill 完封」は長文脈限定の成果であり、DSH 実用条件では当てはまらない。

### 目標の現状（DSH 実用条件で評価）
| 指標 | 判定 |
|---|---|
| prefill | 長文脈(3.8K)では 2.8 倍で勝ち、短文脈(65)では 1.46 倍で負け |
| decode | 1.83 倍で負け |
| 総合（wall） | 1.92 倍で負け |

**目標「prefill・decode 両方で Strata を上回る」は未達。** decode が本質的な課題。

<a id="sec-46"></a>
## 46. DFlash2 は現ビルドでも完全に有害（確定）

MMA スタブ修正後も再検証（16GB v2、API経由、256生成）:
```
mode=dflash2  draft_n=1736  draft_n_accepted=3  decode=0.91 tok/s
```
**1736 回ドラフトして 3 回しか当たらない（受理率 0.17%）。decode は 0.91 tok/s で、
--no-draft 時の 37 tok/s に対して約 1/40。** DFlash2 は AMD 経路では実用にならない。
→ **`--no-draft` を必須**とする（既定で無効にすべき）。

<a id="sec-47"></a>
## 47. フォーク・派生モデルの調査

### 分かったこと
1. **RDNA4 対応の YASAKANI フォークは見つからなかった**（公式リポジトリとリリースのみ）。
2. **Qwen4-35B-A3B には llama.cpp / GGUF の公式導線がある**（unsloth の `UD-Q4_K_XL`）。
   llama.cpp は MTP 併用で RTX 4090 上 178 tok/s との報告。Ollama / vLLM FP8 も存在。
   → **LNORD を経由しない実行経路**であり、今回の律速（LNORD の LUT デコード）を根本的に回避できる。
3. ただし当機には既に `<QWEN4_DIR>\bin\vulkan-x64\llama-server.exe` があり、
   過去測定では Vulkan の decode は 18.6〜22.5 tok/s（8K〜64K）と Strata の 64 より遅い。
   → GPU が違うため 4090 の数値は当てにならない。
4. GitHub の `gfx1200` トピックに RDNA4/Vulkan・MoE residency・量子化を扱う Rust プロジェクトがある。

### 評価
- 「YASAKANI の LNORD を最適化し続ける」より、**GGUF(Q4_K)+llama.cpp 系で同じモデルを動かす**方が
  理論上は近道（LNORD の LUT 律速を丸ごと回避）。ただし当機の Vulkan 実測は Strata より遅く、
  ROCm/HIP 版 llama.cpp のビルドが必要になる可能性がある。
- これは「YASAKANI の最適化」ではなく**実行基盤の乗り換え**であり、目的関数が変わる。

<a id="sec-48"></a>
## 48. 他モデル・他手法の棚卸し（カーネル再設計は中断）

### 当機に既にあったもの
- **llama.cpp の ROCm ビルド**: `<QWEN4_DIR>\bin\rocm-10.0-x64\llama-server.exe`（HIP バックエンド）
  - 他に Vulkan ビルドもあり（`vulkan-x64`）
- **GGUF モデル群**:
  | サイズ | ファイル |
  |---|---|
  | 10.73 GB | `Qwen4-35B-A3B-engram-IQ4_NL.gguf`（engram テーブル。単体では読めず: split idx 1） |
  | 10.73 GB | `Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf`（分割の2/2） |
  | 15.58 GB | `qwen4-35b-a3b-iq3xxs-trunk40.gguf`（**単一ファイル**、`<QWEN4_DIR>\strata\`） |
  | 18.55 GB | `qwen4-35b-a3b-trunk40.gguf`（単一、同上） |
  | 19.11 GB | `UD-IQ4_XS-00001-of-00002` |
  | 22.47 GB | `qwen4-35b-a3b-q4kxl-trunk40.gguf`（単一、同上） |
  | 23.02 GB | `UD-Q4_K_XL-00001-of-00002` |
  | 20.27 GB | `engram-Q8_0.gguf`（engram テーブル） |
- ollama は未導入。

### 重要な発見
- `trunk40` GGUF が **`<QWEN4_DIR>\strata\`** に置かれている。つまり **Strata 自身が GGUF 系の
  モデル（iq3xxs / q4kxl / trunk40）を読み込んでいる可能性が高い**。
  Strata の高速性の源泉がここにあるなら、同じ GGUF を llama.cpp ROCm で動かせば
  YASAKANI(LNORD) を経由せずに同等以上の性能が期待できる。
- `trunk40` = 40層の本体、`engram` = N-gram テーブル（LLM 本体とは別ファイル、SSD 常駐可）。

### 試行と結果
- `engram-IQ4_NL.gguf` 単体 → 「illegal split file idx: 1、最初の分割で読め」で失敗（テーブル側）。
- `iq3xxs-trunk40.gguf` → **パス違い**（`<QWEN4_DIR>\models\` ではなく `<QWEN4_DIR>\strata\`）で失敗。
- いずれも Strata は復帰済み・health OK。

### 次ラウンド
正しいパス `<QWEN4_DIR>\strata\qwen4-35b-a3b-iq3xxs-trunk40.gguf` で llama-server (ROCm) を起動し、
同一の DSH 風リクエストで prefill/decode/wall を測定して Strata・YASAKANI と3者比較する。

### 48.1 llama.cpp ROCm での trunk40 読み込み結果
正しいパス `<QWEN4_DIR>\strata\qwen4-35b-a3b-iq3xxs-trunk40.gguf` で起動:
```
E llama_model_load: error loading model: check_tensor_dims: tensor 'per_layer_token_embd.weight' not found
```
- **trunk40 GGUF は PLE（per-layer token embedding = engram テーブル）を含まない。**
  Qwen4 は PLE が必須のアーキテクチャなので、trunk40 単体ではロードできない。
- `engram-IQ4_NL.gguf` 側は「illegal split file idx: 1 / 最初の分割で読め」と言われたため、
  両者は**論理的な分割セット**として扱う必要がある（命名規則か llama.cpp の専用オプションが必要）。
- llama.cpp 側で Qwen4 の engram をどう与えるか（別ファイル指定の有無、分割命名規則）は未調査。

### 現時点の3者状況
| 実装 | prefill(長) | prefill(短) | decode | 状態 |
|---|---|---|---|---|
| YASAKANI | **365〜378** | 81.6 | 37.1 | 動作・品質正常 |
| Strata | 132 | **119.4** | **67.8** | 本番稼働中 |
| llama.cpp ROCm | — | — | — | **モデル読み込みで未解決**（PLE 必須） |

### 次ラウンド
1. llama.cpp が Qwen4 の engram/PLE をどう読む仕様かを確認
   （`--model-draft` 的な別ファイル指定、または分割命名の正規化）。
2. それが難しければ trunk40 を使わず、`UD-Q4_K_XL` 等の完全な分割セット（00001+00002 が揃っている）で試す。
   → `<QWEN4_DIR>\lmstudio-pack\Qwen4-35B-A3B-GGUF\` に 00001/00002 が揃っている。
3. 起動できたら DSH 風条件で3者比較。

### 48.2 llama.cpp 側のファイル構成が判明（GGUF は「本体」と「PLE」が別ファイル）
| ファイル | 中身 | 単体ロード |
|---|---|---|
| `qwen4-35b-a3b-*-trunk40.gguf` | **モデル本体（40層）だが PLE を含まない** | `per_layer_token_embd.weight` not found |
| `Qwen4-35B-A3B-engram-*.gguf` | **PLE(N-gram)テーブルのみ**（アーキテクチャ情報なし） | `unknown model architecture: ''` |
| `Qwen4-35B-A3B-UD-*.gguf`（00001+00002） | **完全なモデル**（PLE 同梱と推定） | 未試行 |

- llama.cpp には `-lzm, --lazy-mode MODE`（per-layer embeddings のオンデマンド読み込み）がある。
  ただし **PLE が同一 GGUF 内に含まれている前提**。
- したがって完全なセットは `UD-IQ4_XS`（00001: 19.11GB + 00002: 10.73GB = **29.84GB**）のみ。
- **16GB VRAM では 19GB の重み＋KV は収まらない**ため、部分オフロード（`-ngl` を下げる）か
  `--lazy-mode` での PLE 退避が必須。速度は大幅に落ちる見込み。

### llama.cpp 経路の評価（現時点）
- ファイル構成の理解は進んだが、**当機の 16GB VRAM では 35B + 10GB PLE を扱うには
  部分オフロードが必要で、Strata(67.8 tok/s decode) を超える見込みは薄い**。
- 一方 **YASAKANI は PLE をホストRAMに置く設計**で 15.07GiB に収めている。これは当機の
  16GB という制約に対する正しい設計であり、LNORD の速度以前に**載るかどうか**で優位。
- 結論: llama.cpp/GGUF 経路は「16GB に収まらない」ため、当機での本命にはならない可能性が高い。

### 次ラウンド
`UD-IQ4_XS` の完全セットで `-lzm` + 部分オフロードを試し、実測でこの結論を確認する
（駄目なら llama.cpp 経路は打ち切り、報告に確定させる）。

### 48.3 【確定】llama.cpp ROCm は 16GB では大幅に遅い（3者比較完成）
`UD-IQ4_XS` の完全セット（00001+00002 = 29.84GB）で llama-server (ROCm) を起動 → **起動成功**。
DSH 風条件（system+user, 65プロンプトトークン, 512生成, temperature 0, 3回）で測定:

| 実装 | wall 中央値 | prefill | decode | 備考 |
|---|---|---|---|---|
| **Strata** | **7,600 ms** | **119.4** | **67.8** | 本番稼働中 |
| YASAKANI | 14,611 ms | 81.6 | 37.1 | LNORD |
| llama.cpp ROCm | **42,041 ms** | 24.0 | **12.2** | 29.84GB→部分オフロード |

- llama.cpp は **Strata の 5.5 倍遅い**。29.84GB が 16GB VRAM に収まらず、大量に CPU オフロード
  されるため。`-ngl 99` 指定でも自動フィットで大半が CPU に落ちる。
- **16GB という制約下では、PLE をホストRAMに置いて 15.07GiB に収める YASAKANI の設計が正しく、
  GGUF 経路は構造的に不利**であることが実測で確定。

### 最終結論（当機 RX 9060 XT 16GB / gfx1200）
| 指標 | YASAKANI | Strata | 判定 |
|---|---|---|---|
| prefill（長文脈 3.8K） | 365〜378 | 132 | **YASAKANI 2.8倍** |
| prefill（短文脈 65） | 81.6 | 119.4 | Strata 1.46倍 |
| decode | 37.1 | 67.8 | Strata 1.83倍 |
| DSH 実用 wall | 14,611 ms | 7,600 ms | **Strata 1.92倍** |

- **目標「prefill・decode 両方で Strata を超える」は未達。**
- prefill は長文脈限定で勝つ。decode は一貫して負ける。
- 代替手段（GGUF+llama.cpp ROCm）は 5.5 倍遅く、選択肢にならない。
- decode を超えるには **LNORD デコードのカーネル再設計**が必要だが、ユーザー指示により中断中。
