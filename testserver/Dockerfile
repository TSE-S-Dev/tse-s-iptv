# TSE-S IPTV test server: an Xtream Codes-compatible provider with free, legal test content.
FROM python:3.12-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg fonts-dejavu-core curl \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY server/ /app/server/
COPY media/generate.sh /app/media/generate.sh
COPY tests/ /app/tests/
RUN chmod +x /app/media/generate.sh

ENV MEDIA_DIR=/media \
    PORT=8080 \
    PYTHONUNBUFFERED=1 \
    XTREAM_USERS="demo:demo:4,limited:limited:1,expired:expired:1:Expired"

EXPOSE 8080
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=5 \
  CMD curl -fs http://localhost:8080/health || exit 1

CMD ["python3", "-m", "server.app"]
