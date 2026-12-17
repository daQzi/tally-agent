FROM python:3.12-slim

RUN apt-get update && apt-get install -y --no-install-recommends curl \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --uid 10001 tally

WORKDIR /app
COPY server/coord/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY server/coord/app.py server/coord/push.py shared/network/default_endpoints.json ./
RUN mkdir -p /data && chown -R tally:tally /app /data

USER tally
EXPOSE 8080
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8080"]
