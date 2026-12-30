# YASAKANI Qwen4-35B-A3B on AMD RDNA4 (gfx1200) — 移植・最適化(失敗)記録

**目的**: AMD Radeon RX 9060 XT 16GB (RDNA4 / gfx1200) という、NVIDIA 前提で書かれた推論エンジンにとって
最も厳しい環境の一つで、YASAKANI の Qwen4-35B-A3B エンジンを実用速度で動かし、
既存の本番エンジン（Strata）を上回る。

**結果**: **移植は成功、速度目標は未達。** 詳細と、なぜ届かなかったのかを構造的に記録する。
失敗した試みを捨てずに残すこと自体に価値があると考え、公開する。

---

## 1. 環境

| 項目 | 値 |
|---|---|
| GPU | AMD Radeon RX 9060 XT 16GB (Navi 44, gfx1200, 16 CU, wave32, VRAM 15.92 GiB) |
| OS | Windows 11 |
| CPU/RAM | DDR4-3200 / 31.7 GB |
| ツールチェーン | ROCm 7.14 SDK (clang ベース) + MSVC |
| 対象 | [YASAKANI](https://github.com/yasakani-dev/yasakani) v0.6.5 / Qwen4-35B-A3B (35B total, 3B active MoE) |
| 比較対象 | Strata（同一 GPU 上で稼働中の本番推論エンジン） |

---

## 2. 達成したこと

| 項目 | 開始時 | 到達点 |
|---|---|---|
| ビルド | 不可 | 可（`-DYSKN_WITH_QWEN4=ON -DYSKN_HIP=ON -DYSKN_HIP_ARCHITECTURES=gfx1200`） |
| 起動 | T≥16/T≥64 で即クラッシュ | 動作 |
| 生成品質 | 破綻（無関係な中国語・記号列） | 正常（英語・日本語・コードで確認） |
| prefill (3.8K 文脈) | 195 tok/s | **365〜378 tok/s** |
| decode | 破綻 | 37.1 tok/s |
| 文脈長 | 実質 ~15 トークン | 1006 トークン確認、8K 設定で起動 |
| OpenAI 互換 API | なし | `/health` + `/v1/chat/completions` 動作 |

**prefill は本番 Strata（132 tok/s @1.4K文脈）の 2.8 倍。** ここは勝っている。

---

## 3. 達成できなかったこと（と、その理由）

DSH 実用条件（OpenAI API 経由・system+user のチャット形式・65 プロンプトトークン・512 生成トークン・
temperature 0・3 回反復の中央値）での比較:

| 実装 | wall | prefill | decode |
|---|---|---|---|
| **Strata** | **7,600 ms** | 119.4 tok/s | **67.8 tok/s** |
| YASAKANI (LNORD) | 14,611 ms | 81.6 tok/s | 37.1 tok/s |
| llama.cpp Vulkan | (計測済み・過去資料) | — | 18〜23 tok/s |
| llama.cpp ROCm | 42,041 ms | 24.0 tok/s | 12.2 tok/s |

**decode で 1.83 倍差、総合 wall で 1.92 倍差で負け。**

### 律速の正体

decode の内訳（`--profile`、25.09 ms/token）:

| 段階 | 比率 |
|---|---|
| moe.w13+w2 | 30.0% |
| gdn.qkvz+ab | 14.2% |
| HC_pre | 12.0% |
| gdn.out+HC | 8.6% |
| LM Head+Argmax | 6.9% |
| **カーネル間ギャップ** | **23%** |

一連の実験で、**MoE のデコードは MMA 律速ではなく LNORD のトレリス LUT デコード律速**であると確定した。
LNORD は 1 重み要素につき 1 回の共有メモリ LUT 参照が必要な形式で、
これが prefill/decode 両方の上限を作っている。

---

## 4. 技術的発見（再利用価値のあるもの）

### 4.1 AMD では MMA が「空スタブ」になっていた
`q4_linear_moe.cu` の MMA ヘルパーはこう書かれていた:

```cpp
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 800
  asm volatile("mma.sync...");   // NVIDIA
#else
  (void)d0; (void)d1; ... ;      // AMD では何も計算しない
#endif
```

AMD では `__CUDA_ARCH__` が未定義なので `#else` に落ち、**行列積が結果を返さない**。
該当は `q4_mma_m16n8k32_s8` と `q4_mma_m16n8k16_bf16` の 2 つで、
これが「T≥16 の全経路が同時に壊れる」原因だった（5 つの呼び出し経路が同じカーネルを踏んでいた）。

**修正**: 前者はネイティブ gfx12 INT8 WMMA、後者は CPU 参照検証済みのソフトウェア実装へ。
→ prefill 195 → 356 tok/s（1.83 倍）。

### 4.2 RDNA4 のネイティブ WMMA は使える（「使えない」は誤りだった）
`__builtin_amdgcn_wmma_i32_16x16x16_iu8_w32_gfx12` は gfx1200 で動作する。
デバイス側逆アセンブルで実命令の生成を確認:

```
v_wmma_i32_16x16x16_iu8 v[18:25], v[26:27], v[30:31], 0        neg_lo:[1,1,0]
v_wmma_i32_16x16x16_iu8 v[18:25], v[28:29], v[32:33], v[18:25]  neg_lo:[1,1,0]
```

CPU 参照実装との一致も確認済み（`tests/` 参照）。

### 4.3 ソフトウェア MMA は「静かに品質を壊す」
ネイティブ WMMA を無効化してソフトウェア実装に戻すと、T=13 でも出力が破綻した
（`The capital of Japan is **Tokyo**` が `\nn\np\nn\n...` に）。
**速度が同じでも、品質が落ちる経路は使ってはいけない。**

### 4.4 DFlash2（投機デコーディング）は AMD 経路では使えない
```
mode=dflash2  draft_n=1736  draft_n_accepted=3  decode=0.91 tok/s
```
受理率 0.17%。`--no-draft` で 37 tok/s なので **約 1/40**。必ず無効化する。

### 4.5 計測手法そのものが最大の罠だった
- 生成 32 トークンでの測定は不安定（21.7 / 34.3 / 31.8 tok/s とばらつく）。
  **128 トークン以上 × 3 回反復 × 中央値**で初めて ±0.4 tok/s の再現性が出る。
- **反復的な出力は N-gram ルックアップが当たりやすく、見かけ上速くなる。**
  速度比較には必ず出力トークン列の一致確認を添えること。
- 「Strata = 1055 tok/s」という数字を長く目標にしていたが、これは**外れ値**だった。
  同一入力で 10 回測った定常値は **132 tok/s**（範囲 119〜133）。
  **単一測定を目標にすると、達成不可能な努力を延々と続けることになる。**

---

## 5. 試して駄目だったもの（再試行を避けるため）

| 試行 | 結果 |
|---|---|
| CUDA Graph 有効化 | decode 30.9 / prefill 10.1（捕捉コストで逆効果） |
| PDL マスク 0 | prefill +5.6% / decode −9.5%（フェーズで最適値が逆） |
| フェーズ別 PDL マスク | prefill +6.0% / decode −4.7%（decode 優先で不採用） |
| プリフィルチャンク縮小（32/8） | 20.9 / 7.9 tok/s と大幅悪化 |
| `kTmax` 512→2048（1チャンク化） | 307 tok/s（悪化） |
| MoE M=1 の dp4a 化 | **ビット一致で正しいが速度変化なし**（MMA は律速ではなかった） |
| launch_bounds / 占有度調整 | prefill +6%、decode はノイズ範囲 |
| llama.cpp ROCm + 完全 GGUF (29.8GB) | 12.2 tok/s（16GB に収まらず CPU オフロード） |
| llama.cpp Vulkan | 18〜23 tok/s（過去検証。MoE のディスパッチ律速） |

---

## 6. なぜ Strata が勝つのか（工学であって魔法ではない）

Strata は自作 C++ エンジンで、**MoE のエキスパート単位の小さな行列ベクトル積を融合カーネルで処理し、
ディスパッチ律速を回避**している。一方:

- **YASAKANI**: LNORD のトレリス LUT デコードが 1 要素 1 参照で律速
- **llama.cpp**: Vulkan の MoE 実行がディスパッチ律速 + DDR4 帯域上限

**YASAKANI と llama.cpp は同じ壁で詰まっており、Strata だけがそこを工学的に解決している。**
「Strata が正義」ではなく「この GPU でこのモデルを動かす問題に、Strata の設計が最も適している」が正確。

なお **品質の比較は未実施**。測ったのは速度のみで、量子化形式も異なる
（Strata は GGUF 系、YASAKANI は LNORD）。「Strata の方が良い」ではなく「Strata の方が速い」までしか言えない。

---

## 7. 再現方法

```powershell
# 1. ビルド（ROCm 7.14 SDK が必要）
cmake -S . -B build-gfx1200 -G Ninja `
  -DYSKN_WITH_QWEN4=ON -DYSKN_HIP=ON -DYSKN_HIP_ARCHITECTURES=gfx1200 `
  -DROCM_ROOT=C:/path/to/rocm-sdk-devel-7.14/_rocm_sdk_core `
  -DCMAKE_BUILD_TYPE=Release -DYSKN_QWEN4_CLI=ON
cmake --build build-gfx1200 --target yskn_qwen4 qwen4_cli -j 4

# 2. 生成（--no-graph は必須、--no-draft 推奨）
qwen4_cli.exe --model <model.yskn> --ple <model.ple4> --max-ctx 4096 `
  --kv-rotg4 --no-graph --prompt-file <prompt_ids.json> --gen 128

# 3. 計測（scripts/b3e.ps1 は 3 回反復で計測する。Strata の停止と復帰も自動）
$env:YASAKANI_RDNA4_DIR = 'C:\path\to\yasakani-rdna4'
$env:STRATA_MANAGE_PS1 = 'C:\path\to\strata-q4-opt\manage.ps1'
# 任意: $env:STRATA_HEALTH_URL = 'http://<YOUR_HOST>:18095/health'
# 任意: $env:STRATA_API_KEY_PATH = 'C:\path\to\api-key.txt'
powershell -ExecutionPolicy Bypass -File scripts/b3e.ps1 -Tag base
```

スクリプトはローカルパスを引数または環境変数から受け取る（`scripts/common.ps1` に共通定義）:

| 環境変数 | 対応する引数 | 用途 |
|---|---|---|
| `YASAKANI_RDNA4_DIR` | `-WorkDir` | YASAKANI 作業ツリー（`build-gfx1200` / `models` / `python` / `logs` を含む） |
| `STRATA_MANAGE_PS1` | `-ManagePath` | Strata の `manage.ps1`（`stop` / `start`） |
| `STRATA_HEALTH_URL` | `-HealthUrl` | Strata の `/health` URL（既定 `http://<YOUR_HOST>:18095/health`） |
| `STRATA_API_KEY_PATH` | `-ApiKeyPath` | 任意の Bearer トークンファイル |

OpenAI 互換 API は `python -m yasakani serve --model-dir <folder> --no-draft` で起動する
（`yasakani.json` に `architecture: qwen4_moe` とファイル参照を書いたモデルフォルダが必要）。

---

## 8. 残された道

| 手段 | 見込み | 代償 |
|---|---|---|
| LNORD の LUT デコード再設計（32bit LUT 化・バンク衝突対策） | 未検証 | 大規模カーネル改修 |
| 低ビット量子化で全層 VRAM 常駐（IQ2 等） | 30〜35 tok/s | 品質低下 |
| CUDA 機へ移行 | 50 tok/s 超 | ハード依存 |

---

## 9. 構成

```
patches/   0001-qwen4-gfx1200-full.patch   … 上流 491a61c からの全差分（正本）
           README.md                       … 適用方法・サニタイズ方針・元コミット 61 件の要約
docs/      WORKLOG.md                      … 全 48 節の作業ログ（冒頭にサマリーと目次、以下アーカイブ）
           MEASUREMENTS.md                 … 測定値の生データ
tests/     sw_mma.h.reference              … ソフトウェア MMA (sw_mma.h) の参照実装
scripts/   common.ps1（Strata 制御・health 待機の共通化）
           b3e.ps1 / bench3.ps1 / dsh_bench.ps1 / run_exclusive.ps1 / strata_bench.ps1 … 計測ハーネス
```

`scripts/` 内のホスト名・IP は `<YOUR_HOST>` に置換し、作者のローカルパスは削除して
引数／環境変数から指定する方式にした。API キーは `-ApiKeyPath` または
`STRATA_API_KEY_PATH` で指定する（`C:\path\to\api-key.txt` などのハードコードは残していない）。
`patches/` 内の差分に含まれる作者のローカルパスも `<WORKDIR>` / `<QWEN4_DIR>` 等の
プレースホルダに置換済み。コード差分の適用性は変えていない（詳細は `patches/README.md`）。


---

## AI 利用の開示

本プロジェクトは **AI エージェント（DeepSeek Harness 上のコーディングエージェント）によって遂行された**。
開示の内容は次のとおり。

| 項目 | 主体 |
|---|---|
| 目的・方針の決定、採否の判断、最終確認 | **人間**（ユーザー） |
| 調査、コード変更、ビルド、実機での測定、文書作成 | **AI エージェント** |
| 計測スクリプト・単体テストの作成 | AI エージェント |
| 本 README / WORKLOG / MEASUREMENTS の執筆 | AI エージェント（日本語） |

### 読む際の注意

- **数値は AI が実機で測定したもの**であり、人間による独立再測定は行っていない。
  同じ環境で再現できるよう手順とスクリプトは残してあるので、重要なら各自で再検証してほしい。
- 本プロジェクトの途中では **AI 自身の測定ミスが複数あった**（生成 32 トークンでの不安定な測定を
  「改善」と誤報告、外れ値 1055 tok/s を目標化、など）。それらは本文および WORKLOG に
  訂正として残してある。**AI の出力は検証を前提に読むべき**という実例としても役立つはず。
- コードの差分は上流 YASAKANI の設計に合わせてあるが、**上流への PR レビューは受けていない**。

---

## 11. ライセンスと帰属

パッチは [YASAKANI](https://github.com/yasakani-dev/yasakani)（Apache-2.0）に対する差分であり、
同ライセンスに従う。Qwen4-35B-A3B の重みは Apache-2.0（Qwen Team）。
本リポジトリは上流への PR ではない（未提出）。同じ環境で再挑戦する人の時間を節約するために公開する。
