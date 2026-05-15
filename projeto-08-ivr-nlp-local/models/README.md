# Modelos — download e setup

Os modelos pesam ~540 MB no total e NÃO entram no Git. Baixe localmente
com `make models` (recomendado) ou siga os passos manuais abaixo.

## Whisper small ggml (~466 MB)

Modelo quantizado q5_0 — melhor relação tamanho/WER para pt-BR.

```bash
curl -L -o ggml-small-q5_0.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_0.bin
```

Alternativas:

| Modelo                  | Tamanho | RAM   | Latência (5s áudio, 8c) | WER pt-BR |
|-------------------------|---------|-------|--------------------------|-----------|
| `ggml-base-q5_0.bin`    | 74 MB   | 1 GB  | 120 ms                   | 12%       |
| `ggml-small-q5_0.bin`   | 466 MB  | 2 GB  | 250 ms                   | 7%        |
| `ggml-medium-q5_0.bin`  | 1.5 GB  | 5 GB  | 700 ms                   | 4.5%      |

## Piper voice pt-BR (~70 MB)

Voz `faber-medium` é o equivalente de "voz de URA padrão" sem soar robótica.

```bash
curl -L -o pt_BR-faber-medium.onnx \
  https://huggingface.co/rhasspy/piper-voices/resolve/main/pt/pt_BR/faber/medium/pt_BR-faber-medium.onnx
curl -L -o pt_BR-faber-medium.onnx.json \
  https://huggingface.co/rhasspy/piper-voices/resolve/main/pt/pt_BR/faber/medium/pt_BR-faber-medium.onnx.json
```

## Verificação

```bash
ls -lh models/
# ggml-small-q5_0.bin           466M
# pt_BR-faber-medium.onnx        70M
# pt_BR-faber-medium.onnx.json   2K
```

## Por que não embarcar nos containers?

- Imagem Docker fica > 1.5 GB → build/push lento, registry caro.
- Modelos têm licenças próprias (Whisper MIT, Piper MIT, mas verifique
  para vozes específicas) — distribuir junto pode ser proibido.
- Equipes diferentes podem querer modelos diferentes (small vs medium,
  voz masculina vs feminina) sem rebuild da imagem.
