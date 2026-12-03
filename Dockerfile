# =====================================================================
#  Orientation BAC — Render / Google Cloud Run
#  R + Shiny + Python Playwright + Chromium
#  Le port est fourni par la variable PORT (Render, Cloud Run).
#  smoke_test.R fait ÉCHOUER le build si quelque chose manque, avec le
#  message d'erreur réel.
#  app.R est utilisé tel quel (aucune modification).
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
# python3-dev : fournit libpython3.x.so, indispensable à reticulate.
RUN apt-get update && apt-get install -y --no-install-recommends \
        python3 python3-venv python3-pip python3-dev \
        ca-certificates curl \
        libcurl4-openssl-dev libssl-dev libxml2-dev libpng-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

# ---------- 2. Python : venv + Playwright + Chromium HEADLESS SHELL ----------
# --only-shell : installe uniquement chromium-headless-shell (version la plus
# légère, ~400 Mo de moins que le Chromium complet). Playwright l'utilise
# automatiquement pour launch(headless = TRUE), donc app.R n'a pas à changer.
# Ensuite on retire les polices exotiques (CJK, thaï, emoji) inutiles pour du
# texte français, ainsi que les caches.
RUN python3 -m venv /opt/venv \
    && /opt/venv/bin/pip install --no-cache-dir --upgrade pip \
    && /opt/venv/bin/pip install --no-cache-dir playwright \
    && mkdir -p /opt/pw-browsers \
    && /opt/venv/bin/playwright install --with-deps --only-shell chromium \
    && chmod -R a+rX /opt/pw-browsers \
    && ( dpkg -l | awk '/^ii/ {print $2}' \
         | grep -E '^(fonts-wqy-zenhei|fonts-ipafont-gothic|fonts-tlwg-loma-otf|fonts-unifont|fonts-noto-color-emoji|fonts-freefont-ttf|xfonts-.*)$' \
         | xargs -r apt-get purge -y || true ) \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /root/.cache /tmp/* /var/tmp/*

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

# Fins de ligne Windows -> Linux (app.R est en CRLF).
RUN sed -i -e 's/\r$//' app.R smoke_test.R

# ---------- 6. Tests de construction ----------
RUN Rscript --vanilla smoke_test.R

# ---------- 7. Lancement ----------
# Le port vient de PORT (défini par Render / Cloud Run) ; 8080 par défaut.
EXPOSE 8080
CMD ["Rscript", "-e", "shiny::runApp('/home/user/app', host = '0.0.0.0', port = as.integer(Sys.getenv('PORT', '8080')))"]
