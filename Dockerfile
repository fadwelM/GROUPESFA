# =====================================================================
#  Orientation BAC — Google Cloud Run
#  R + Shiny + Python Playwright + Chromium
#  Cloud Run fournit le port dans la variable PORT (8080 par défaut).
#  Les tests de la construction (smoke_test.R) font ÉCHOUER le build si
#  quelque chose manque : mieux vaut le voir ici qu'à l'ouverture de l'app.
# =====================================================================
FROM rocker/r-ver:4.4.2

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PLAYWRIGHT_BROWSERS_PATH=/opt/pw-browsers \
    RETICULATE_PYTHON=/opt/venv/bin/python

# ---------- 1. Paquets système ----------
RUN apt-get update && apt-get install -y --no-install-recommends \
        python3 python3-venv python3-pip \
        ca-certificates curl \
        libcurl4-openssl-dev libssl-dev libxml2-dev libpng-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

# ---------- 2. Python : environnement virtuel + Playwright + Chromium ----------
RUN python3 -m venv /opt/venv \
    && /opt/venv/bin/pip install --upgrade pip \
    && /opt/venv/bin/pip install playwright \
    && mkdir -p /opt/pw-browsers \
    && /opt/venv/bin/playwright install --with-deps chromium \
    && chmod -R a+rX /opt/pw-browsers \
    && rm -rf /var/lib/apt/lists/*

# ---------- 3. Paquets R ----------
RUN R -q -e 'install.packages(c("shiny", "callr", "reticulate"), Ncpus = 2)' \
    && R -q -e 'for (p in c("shiny", "callr", "reticulate")) if (!requireNamespace(p, quietly = TRUE)) stop("Paquet R manquant : ", p)'

# ---------- 4. Utilisateur non-root ----------
RUN old="$(getent passwd 1000 | cut -d: -f1)"; \
    if [ -n "$old" ]; then userdel -r "$old" 2>/dev/null || userdel "$old" || true; fi; \
    useradd -m -u 1000 -s /bin/bash user

USER user
ENV HOME=/home/user
RUN mkdir -p /home/user/app
WORKDIR /home/user/app

# ---------- 5. Application ----------
COPY --chown=user:user app.R smoke_test.R ./

# Fins de ligne Windows -> Linux.
# Playwright est déjà installé dans /opt/venv ; app.R utilise directement
# RETICULATE_PYTHON et ne doit pas créer un environnement Python concurrent.
RUN sed -i -e 's/\r$//' app.R smoke_test.R

# ---------- 6. Tests de construction ----------
RUN Rscript --vanilla smoke_test.R

# Cloud Run définit PORT (8080) ; on écoute sur toutes les interfaces.
ENV PORT=8080
EXPOSE 8080
CMD ["Rscript", "-e", "shiny::runApp('/home/user/app', host = '0.0.0.0', port = as.integer(Sys.getenv('PORT', '8080')))"]
