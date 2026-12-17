# AUTOAI agent container for Amazon Bedrock AgentCore Runtime (linux/arm64 is required).
#
# The image has deliberately NO RUN steps. Python dependencies are pip-installed on the
# build host into build/deps with --platform manylinux2014_aarch64 (see
# scripts/build_push_images.sh), then copied in. An x86 laptop can therefore build
# this arm64 image with plain `docker buildx build --platform linux/arm64`,
# without QEMU emulation.
FROM public.ecr.aws/docker/library/python:3.12-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONPATH=/app/deps:/app \
    HOME=/tmp \
    PORT=8080

COPY --chown=1000:1000 build/deps /app/deps
COPY --chown=1000:1000 app /app

WORKDIR /app
USER 1000:1000
EXPOSE 8080
CMD ["python", "/app/server.py"]
