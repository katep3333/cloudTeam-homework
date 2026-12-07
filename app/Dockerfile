FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

COPY requirements.txt .
RUN pip install -r requirements.txt

COPY main.py .

# Run as non-root (matches runAsUser in the ScaledJob securityContext)
RUN useradd --uid 10001 --no-create-home appuser
USER 10001

ENTRYPOINT ["python", "main.py"]
