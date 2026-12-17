# syntax=docker/dockerfile:1
# Self-hosted embedding model as a Lambda container image (linux/amd64, Lambda x86_64).
# The BGE model weights are downloaded at BUILD time and baked into /opt/models, so
# the function runs fully offline inside the VPC (no NAT gateway needed).
FROM public.ecr.aws/lambda/python:3.12

ENV FASTEMBED_CACHE_PATH=/opt/models \
    HF_HOME=/opt/hf \
    HF_HUB_DISABLE_TELEMETRY=1

COPY requirements.txt /tmp/requirements.txt

# The optional "cacert" BuildKit secret supports TLS-inspecting proxies such as Cloudflare WARP.
# It is only used during the build and is never stored in an image layer.
RUN --mount=type=secret,id=cacert \
    if [ -s /run/secrets/cacert ]; then \
      export PIP_CERT=/run/secrets/cacert REQUESTS_CA_BUNDLE=/run/secrets/cacert SSL_CERT_FILE=/run/secrets/cacert; \
    fi; \
    pip install --no-cache-dir -r /tmp/requirements.txt && \
    python -c "from fastembed import TextEmbedding; m=TextEmbedding(model_name='BAAI/bge-small-en-v1.5', cache_dir='/opt/models'); print(len(list(m.embed(['warm']))[0]))" && \
    chmod -R a+rX /opt/models

COPY handler.py ${LAMBDA_TASK_ROOT}/
COPY kb/ ${LAMBDA_TASK_ROOT}/kb/

CMD ["handler.handler"]
