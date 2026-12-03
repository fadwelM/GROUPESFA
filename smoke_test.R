# Test de construction : exécuté une fois par `docker build`.
# Si une étape échoue, le build s'arrête avec le message d'erreur RÉEL.

etape <- function(txt) cat("\n==== ", txt, " ====\n", sep = "")

# ---------------------------------------------------------------------
etape("1/5  Syntaxe de app.R")
invisible(parse("app.R", encoding = "UTF-8"))
cat("OK\n")

# ---------------------------------------------------------------------
etape("2/5  Paquets R")
for (p in c("shiny", "callr", "reticulate")) {
  if (!requireNamespace(p, quietly = TRUE)) stop("Paquet R manquant : ", p)
}
cat("OK\n")

# ---------------------------------------------------------------------
etape("3/5  Python + Playwright + Chromium (hors R)")
py <- Sys.getenv("RETICULATE_PYTHON", "/opt/venv/bin/python")
cat("Python :", py, "\n")
if (!file.exists(py)) stop("Python introuvable : ", py)

# Vérifie que seul le headless shell (léger) est installé.
nav <- Sys.getenv("PLAYWRIGHT_BROWSERS_PATH", "/opt/pw-browsers")
dossiers <- list.files(nav)
cat("Navigateurs installés :", paste(dossiers, collapse = ", "), "\n")
if (!any(grepl("^chromium_headless_shell-", dossiers))) {
  stop("chromium-headless-shell absent de ", nav)
}
if (any(grepl("^chromium-[0-9]", dossiers))) {
  stop("Le Chromium complet est installé : il alourdit l'image inutilement")
}

code_py <- paste(
  "from playwright.sync_api import sync_playwright",
  "with sync_playwright() as p:",
  "    b = p.chromium.launch(headless=True, args=['--disable-dev-shm-usage','--disable-gpu','--no-sandbox'])",
  "    pg = b.new_page()",
  "    pg.set_content(\"<div class='nm'><span>Fili\\u00e8re</span><span>\\u00c9conomie</span></div>\")",
  "    print('PY-OK', '|'.join(pg.locator('.nm span').all_inner_texts()))",
  "    b.close()",
  sep = "\n")
tmp_py <- tempfile(fileext = ".py")
writeLines(code_py, tmp_py)
sortie <- system2(py, shQuote(tmp_py), stdout = TRUE, stderr = TRUE)
cat(sortie, sep = "\n")
if (!any(grepl("^PY-OK", sortie))) {
  stop("Python/Playwright/Chromium inutilisable, même sans R (voir le détail ci-dessus)")
}
cat("OK\n")

# ---------------------------------------------------------------------
# Même séquence que app.R : sous-processus R (callr) + reticulate
# (avec py_require("playwright"), comme dans app.R) + Playwright.
# Les erreurs sont rattrapées DANS le sous-processus pour que leur
# message ne soit pas perdu.
etape("4/5  Playwright via reticulate dans un sous-processus callr")
test_playwright <- function() {
  tryCatch({
    library(reticulate)
    py_require("playwright")
    sync <- import("playwright.sync_api")
    pw <- sync$sync_playwright()$start()
    browser <- pw$chromium$launch(
      headless = TRUE,
      args = list("--disable-dev-shm-usage", "--disable-gpu", "--no-sandbox"))
    on.exit({
      try(browser$close(), silent = TRUE)
      try(pw$stop(), silent = TRUE)
    }, add = TRUE)
    page <- browser$new_page()
    page$set_content("<div class='nm'><span>Filière</span><span>Économie</span></div>")
    list(ok = TRUE,
         val = unlist(page$locator(".nm span")$all_inner_texts()),
         python = reticulate::py_config()$python)
  }, error = function(e) {
    list(ok = FALSE,
         msg = conditionMessage(e),
         config = tryCatch(paste(capture.output(print(reticulate::py_config())),
                                 collapse = "\n"),
                           error = function(e2) "py_config indisponible"))
  })
}
res <- callr::r(test_playwright, timeout = 180)
if (!isTRUE(res$ok)) {
  stop("Échec Playwright via reticulate :\n", res$msg,
       "\n--- py_config ---\n", res$config, call. = FALSE)
}
cat("Python utilisé par reticulate :", res$python, "\n")
if (!identical(res$val, c("Filière", "Économie"))) {
  stop("Réponse inattendue : ", paste(res$val, collapse = " | "))
}
cat("OK (accents conservés)\n")

# ---------------------------------------------------------------------
etape("5/5  Chargement de app.R + fichiers de l'appli mobile (PWA)")
invisible(source("app.R", encoding = "UTF-8"))
for (f in c("manifest.webmanifest", "sw.js", "icon.svg")) {
  if (!file.exists(file.path("www", f))) stop("Fichier PWA manquant : www/", f)
}
cat("OK\n")

cat("\nSMOKE TEST OK\n")
