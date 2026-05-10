# orchestrator/Dockerfile — Python 3.11-slim com modelo Whisper pré-baixado
#
# build: docker build -t ai-ivr-orchestrator:0.1 .
# run:   docker run --gpus=all -p 9092:9092 -e ANTHROPIC_API_KEY=... ai-ivr-orchestrator:0.1

FROM python:3.11-slim AS base

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HF_HOME=/models \
    WHISPER_MODEL=large-v3

# Build deps + runtime: ffmpeg pra resample, libsndfile pro Coqui XTTS
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential ffmpeg libsndfile1 git curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Pré-baixar Whisper (acelera primeiro turno em ~30s)
RUN python -c "from faster_whisper import WhisperModel; \
    WhisperModel('${WHISPER_MODEL}', device='cpu', compute_type='int8')"

COPY main.py .

EXPOSE 9092
HEALTHCHECK --interval=15s --timeout=3s --retries=3 \
    CMD python -c "import socket; s=socket.socket(); s.settimeout(2); s.connect(('127.0.0.1',9092)); s.close()" || exit 1

CMD ["python", "main.py"]
