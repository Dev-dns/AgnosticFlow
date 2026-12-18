# Microservicio generador de PDF (E4 · AGNOSTIC-18)
# Base slim: la imagen final debe pesar menos de 500 MB (criterio del E4).
FROM python:3.15-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PDF_DIR=/data/pdfs \
    # Procesos de uvicorn: cada uno genera PDFs en paralelo con los demás.
    WEB_CONCURRENCY=2

# Pango/HarfBuzz para WeasyPrint y DejaVu para ñ, tildes y € (AGNOSTIC-21)
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        libpango-1.0-0 libpangoft2-1.0-0 libharfbuzz-subset0 fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*

# Usuario sin privilegios. /data/pdfs se crea con su propietario para que
# el volumen con nombre herede los permisos la primera vez que se monta.
RUN useradd --system --uid 10001 --no-create-home pdf \
    && mkdir -p /data/pdfs \
    && chown pdf:pdf /data/pdfs

WORKDIR /srv
COPY requirements.txt .
RUN pip install -r requirements.txt
COPY app ./app

USER pdf
EXPOSE 8000

HEALTHCHECK --interval=10s --timeout=5s --start-period=10s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=4)"]

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
