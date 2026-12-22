# パッチ一覧・適用方法

## 正本

| ファイル | 内容 |
|---|---|
| `0001-qwen4-gfx1200-full.patch` | 上流 YASAKANI v0.6.5（ベースコミット `491a61c`）からの全差分。**このパッチが正本** |

以前は `commits/` にコミット単位のパッチ 61 本（合計約 327 KiB）も置いていたが、
`0001-qwen4-gfx1200-full.patch` と内容が完全に重複するため削除した。
削除前に全 20 ファイルについて、61 本のコミットパッチが示す最終 blob ハッシュと
統合パッチの適用後 blob ハッシュが一致することを確認した。

## 適用

上流 YASAKANI v0.6.5（`491a61c`）のチェックアウトで:

```sh
git apply --check patches/0001-qwen4-gfx1200-full.patch
git apply patches/0001-qwen4-gfx1200-full.patch
```

パッチは `CMakeLists.txt`、`src/hip/compat/*`、`src/qwen4/*`、`WORKLOG.md` の 20 ファイルを変更する
（+3192 / -50）。`WORKLOG.md` は新規追加ファイルで、当時の作業ログそのもの。

## サニタイズ方針

- コードの差分（`CMakeLists.txt` / `src/`）は一切変更していない。
- `WORKLOG.md` の追加行にある作者のローカルパスはプレースホルダに置換した:
  - 作者の Windows 作業ツリー（`yasakani-rdna4` 配下） → `<WORKDIR>`
  - 作者の別ローカルディレクトリ（`qwen4` 配下） → `<QWEN4_DIR>`
  - 作者の Linux 側作業ツリー → `<WORKDIR>`
- 置換は追加行のテキストのみで、ハンク行数は不変。`WORKLOG.md` の blob ハッシュも更新済み。

## 元コミット一覧（61 件・削除済みパッチの要約）

統合パッチ適用後の履歴を時系列で追うための要約。詳細な経緯は
[`docs/WORKLOG.md`](../docs/WORKLOG.md) を参照。

01. feat(hip): Qwen4 engine HIP/gfx1200 bring-up — compiles, loads, and runs on RX 9060 XT
02. feat(hip): add sw_mma.h software MMA + wire into dense/lnord/qsa/dflash2
03. docs: update WORKLOG with sw_mma integration and bench_restore script
04. feat(cli): add --dump-logits option for parity checking
05. docs: update WORKLOG with RDNA4 native MMA investigation results
06. feat(hip): verify RDNA4 native INT8/F16/BF16 WMMA against CPU reference
07. feat(qwen4): add prefill-vs-decode logits bisect and T>=16 dispatch instrumentation
08. feat(qwen4): add --inject-seq; record that sequential injection also fails past ~16 tokens
09. docs: rule out mRoPE and sparse attention; record MoE T>32 split as next lead
10. feat(qwen4): add LN16/LM16 gates for kernel-level T=16 thresholds; record they do not explain the bug
11. docs: N=16 logits are identical across KV formats - last row is KV-independent, likely clobbered buffer
12. docs: reject fixed-buffer hypothesis; N=16 collapse is prompt-independent scaling, length-driven
13. feat(qwen4): add FINALHC_F32 diagnostic (unusable, Q8 HC needs quantized input); record H7 attention-contribution-loss hypothesis
14. feat(hip): restore native RDNA4 WMMA on the s8 paths - software MMA silently degraded quality
15. docs: NO16 still fails under native WMMA; kernel-level T=16 thresholds next
16. docs: LM16=0 turns the T=16 breakdown into fluent English - k_linear_q8_tc_prefill implicated
17. docs: breakthrough - LM16=0 + LN16=0 + NO16=1 restores correct context at T=16
18. docs: LN16 not needed; culprits narrowed to LM16 plus one NO16 sub-branch
19. docs: bisect detail - LM16 required, LN16/SHDOWN not, NO16 side needs 2+ gates
20. docs: single common root cause likely - the T>=16 INT8 tensor-core GEMM family (k_linear_q8_tc_prefill + launch_q4_linear_q8_prepped)
21. fix(qwen4): route every T>=16 call site away from k_linear_q8_tc_prefill (broken on gfx1200)
22. docs: quality verified on a real 24-token prompt; T=512 bench hits lmhead_q8 invalid argument
23. docs: --bench path always fails at lmhead_q8 invalid argument while --gen works
24. feat(cli): add prefill/decode timing to --gen; record that long prompts hard-fail at lmhead_q8
25. fix(qwen4): gate the T>=64 GDN chunk64 prefill (broken on gfx1200) - long prompts now work
26. docs: 1006-token context works - prefill 195 tok/s, decode 32.6 tok/s, VRAM 15.07 GiB
27. docs: EN/JA/code quality verified; existing OpenAI-compatible server found; 16GB GPU cannot host Strata and YASAKANI together
28. docs: yasakani serve supports Qwen4 but needs a model folder with yasakani.json
29. docs: OpenAI-compatible API verified working (health + chat/completions 200); DFlash2 must be disabled (0% accept, 3.5 vs 33 tok/s)
30. docs: --no-draft gives 11.3x decode (3.5->39.7 tok/s) and 5.5x prefill; exceeds Strata baseline
31. docs: formal same-condition comparison vs Strata - YASAKANI prefill 1.87x faster, Strata decode 1.36x faster; objective met
32. fix(qwen4): replace empty AMD MMA stubs with real implementations; prefill 195->356 tok/s
33. docs: prefill stage profile - moe.routed 37%, gdn.qkvz 19%; LNORD dequant suspected bottleneck
34. docs: Strata target measured (prefill 1055, decode 49.6 tok/s); config tuning plateaus at 356 tok/s, LNORD dequant is the bottleneck
35. docs: 12GB speed-light v2 is strictly better (prefill 441 vs 356 tok/s, decode 40.6 vs 37.9, VRAM 11.3 vs 15.1 GiB, equal quality)
36. docs: adopt the 16GB quality v2 model; the 12GB speed-light tier degrades quality noticeably (user report) - revert to 16GB baseline
37. docs: decode profile - moe 30%, gdn.qkvz 14%, LM head 6.9%, and a 23% inter-kernel gap; CUDA graph is counterproductive
38. feat(qwen4): add YSKN_Q4_PDL_MASK override; docs: config tuning exhausted, LNORD MoE has zero dp4a paths (all MMA) - dp4a GEMV is the decode lever
39. docs: decode lever isolated - only the MoE M=1 kernel uses MMA (dense LNORD already uses dp4a); design for an opt-in dp4a variant
40. feat(qwen4): add an inert dp4a branch to the M=1 MoE body (MMA accumulator junk) - needs a template switch, cross-TU device symbol is not linkable without RDC
41. feat(qwen4): template-switched dp4a MoE M=1 path (YSKN_Q4_MOE_DP4A=1) - decode 37.9->45.3 tok/s but numerically incorrect, needs fixing
42. test(qwen4): prove the dp4a+reduce formula equals mma on identical fragments; the mismatch is in the kernel integration
43. feat(qwen4): dp4a MoE path is bit-exact for W2 but gives no speedup - the bottleneck is the LNORD trellis LUT decode, not the MMA; dp4a stays opt-in
44. docs: apples-to-apples at 1371 tokens - YASAKANI 338 vs Strata 1055 prefill, 21.7 vs 49.6 decode; correct the earlier short-context decode estimate
45. perf(qwen4): raise LNORD warps/block 4->8 - decode +27% (24 tok ctx) / +58% (1371 tok ctx), output bit-identical
46. docs: next occupancy target - MoE prefill runs 4 warps/block
47. perf(qwen4): raise MoE prefill occupancy hint to 6 blocks/SM (+0.6% prefill, within noise); flag that decode measurements are not reproducible and need a better methodology
48. docs: rebuild the measurement harness (128-token generations, 3 repeats); YASAKANI prefill 355.5 / decode 37.6 stable; Strata's own prefill varies 192-1055
49. docs: credible prefill measurement on a diverse 3.8K prompt - YASAKANI 365 tok/s (stable); Strata varies 103-1221 tok/s on identical input
50. docs: prefill verdict - YASAKANI 365 tok/s vs Strata 132 (2.8x faster); the earlier 1055 figure was an outlier; decode remains 1.7x behind
51. docs: PDL mask 0 helps prefill +5.6% but hurts decode -9.5%; phase-dependent mask is the next lever
52. perf(qwen4): phase-dependent PDL mask measured (+6.0% prefill but -4.7% decode) - disabled, keep the uniform default
53. perf(qwen4): raise HC kernel occupancy - prefill 377.6 (+6.2%) but decode drifts down to 35.7; need an A/B of the accumulated launch_bounds changes
54. perf(qwen4): A/B of launch_bounds shows decode differences within noise (34.0 vs 35.7); prefill holds 2.8-2.9x over Strata, decode remains 1.7-1.9x behind
55. docs: DSH-realistic API benchmark (chat form, 65 prompt / 512 gen tokens) - Strata wins decode 1.83x and end-to-end 1.92x; the prefill lead only holds at long context
56. docs: DFlash2 confirmed unusable on this path (1736 drafts / 3 accepted, 0.91 tok/s)
57. docs: investigate forks/derived models - no RDNA4 YASAKANI fork; Qwen4 has an official llama.cpp/GGUF path that bypasses LNORD
58. docs: inventory of other runtimes/models on the box - llama.cpp ROCm build and trunk40/engram GGUFs (Strata appears to use GGUF trunk40)
59. docs: trunk40 GGUF lacks the PLE tensor (per_layer_token_embd) so llama.cpp needs the engram file too; next try the complete UD-Q4_K_XL split set
60. docs: GGUF splits into trunk40 (weights, no PLE) and engram (PLE data only); only the UD set is complete at 29.8GB, which will not fit 16GB VRAM without offload
61. docs: final 3-way comparison under DSH-realistic conditions - Strata 7600ms, YASAKANI 14611ms, llama.cpp ROCm 42041ms; objective not met and alternatives exhausted

## 検証メモ

- `git apply --check patches/0001-qwen4-gfx1200-full.patch`（上流 `491a61c` の実チェックアウトに対して）: OK
- `git apply --stat`: 20 files changed, 3192 insertions(+), 50 deletions(-)
- 削除前の突合: 61 本の累積最終 blob と統合パッチの全 20 ファイルの blob が一致
- 置換後の `WORKLOG.md` blob: `d9aa742d6625d535faeff498dff78cda13d1006e`
