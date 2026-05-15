# Projeto 08 — IVR Inteligente NLP Local
#
# Alvos:
#   make setup    — instala deps Python (spacy, aiohttp) + modelo pt
#   make models   — baixa Whisper small + Piper pt_BR-faber-medium
#   make run      — sobe stack docker-compose
#   make test     — roda smoke test SIPp (1 chamada UAC)
#   make clean    — limpa recordings + tts temporários

PYTHON ?= python3
PIP    ?= pip3
MODELS_DIR := models

.PHONY: setup models run test clean lint

setup:
	$(PIP) install -r requirements.txt
	$(PYTHON) -m spacy download pt_core_news_sm

models: $(MODELS_DIR)/ggml-small-q5_0.bin $(MODELS_DIR)/pt_BR-faber-medium.onnx

$(MODELS_DIR)/ggml-small-q5_0.bin:
	mkdir -p $(MODELS_DIR)
	curl -L -o $@ https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_0.bin

$(MODELS_DIR)/pt_BR-faber-medium.onnx:
	mkdir -p $(MODELS_DIR)
	curl -L -o $@ https://huggingface.co/rhasspy/piper-voices/resolve/main/pt/pt_BR/faber/medium/pt_BR-faber-medium.onnx
	curl -L -o $@.json https://huggingface.co/rhasspy/piper-voices/resolve/main/pt/pt_BR/faber/medium/pt_BR-faber-medium.onnx.json

run:
	docker compose up -d
	@echo "Asterisk ARI: http://localhost:8088/ari (user=ivr)"
	@echo "Logs:         docker compose logs -f ivr-handler"

test:
	./tests/smoke.sh

lint:
	$(PYTHON) -m pyflakes src/

clean:
	rm -f /var/spool/asterisk/recording/rec-*.wav
	rm -f /var/spool/asterisk/recording/tts-*.wav
	docker compose down -v 2>/dev/null || true
