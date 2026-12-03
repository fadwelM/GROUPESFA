# Test de construction : exécuté une fois par `docker build`.
# Si une étape échoue, le build s'arrête avec un message clair.

etape <- function(txt) cat("\n==== ", txt, " ====\n", sep = "")

etape("1/4  Syntaxe de app.R")
invisible(parse("app.R", encoding = "UTF-8"))
cat("OK\n")

etape("2/4  Paquets R")
for (p in c("shiny", "callr", "reticulate")) {
  if (!requireNamespace(p, quietly = TRUE)) stop("Paquet R manquant : ", p)
}
cat("OK\n")

# Même séquence que l'application : un sous-processus R (callr) qui pilote
# Playwright/Chromium via reticulate.
etape("3/4  Playwright + Chromium (dans un sous-processus callr)")
test_playwright <- function() {
  library(reticulate)
  use_python(Sys.getenv("RETICULATE_PYTHON", "/opt/venv/bin/python"),
             required = TRUE)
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
  unlist(page$locator(".nm span")$all_inner_texts())
}
res <- callr::r(test_playwright, timeout = 120, show = FALSE)
if (!identical(res, c("Filière", "Économie"))) {
  stop("Playwright a répondu de façon inattendue : ", paste(res, collapse = " | "))
}
cat("OK (accents conservés)\n")

etape("4/4  Chargement de app.R + fichiers de l'appli mobile (PWA)")
invisible(source("app.R", encoding = "UTF-8"))
for (f in c("manifest.webmanifest", "sw.js", "icon.svg")) {
  if (!file.exists(file.path("www", f))) stop("Fichier PWA manquant : www/", f)
}
cat("OK\n")

cat("\nSMOKE TEST OK\n")
