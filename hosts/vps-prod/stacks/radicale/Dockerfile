# Image officielle Radicale (épinglée au digest) + serveur HTTP cheroot pour la production :
# le serveur intégré de Radicale est prévu pour les tests uniquement.
FROM ghcr.io/kozea/radicale:3.9.3@sha256:93f3677e53cab716562b33fa377457ffc994f684ef7df3764ec391bc51b42797
USER root
COPY requirements.txt /tmp/requirements.txt
RUN /app/bin/python -m pip install --no-cache-dir --disable-pip-version-check --require-hashes --only-binary=:all: -r /tmp/requirements.txt \
 && rm /tmp/requirements.txt
USER radicale
