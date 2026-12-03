library(shiny)
library(callr)

options(shiny.host = "0.0.0.0", shiny.port = 3838)

APP_DIR <- getwd()
DOSSIER <- "C:/Users/hp/Documents/test_machin_learning"
if (dir.exists(DOSSIER)) setwd(DOSSIER)

SERIES      <- c("A1", "A2", "B", "C", "D", "F4", "G1", "G2")
MAX_FILIERE <- 3
MAX_GEMINI  <- 6
TTL_FILIERE <- 24 * 7 
TTL_GEMINI  <- 24 * 30

PROMPT_GEMINI <- paste0(
  "Dans ton espace noir de réponse (bloc de code), base ta réponse sur le système ivoirien. ",
  "Donne le résultat en un seul paragraphe en texte bien structuré, justifié, avec un titre centré : ",
  "peux-tu récapituler la liste des 17 meilleurs débouchés professionnels et académiques ",
  "et résumer ces 17 (sans mentionner le chiffre 17, même en lettres, dans le titre) ",
  "meilleurs débouchés de la filière de : "
)

# =====================================================================
# Fichiers PWA (créés au 1er lancement dans www/ — relancer l'app une fois)
# =====================================================================
ecrire_pwa <- function() {
  w <- file.path(APP_DIR, "www")
  dir.create(w, showWarnings = FALSE, recursive = TRUE)
  ecrire <- function(nom, txt) {
    f <- file.path(w, nom)
    if (!file.exists(f)) writeLines(txt, f, useBytes = TRUE)
  }
  ecrire("manifest.webmanifest", paste0(
    '{"name":"Orientation BAC","short_name":"Orientation","start_url":".","scope":".",',
    '"display":"standalone","orientation":"portrait","lang":"fr",',
    '"background_color":"#f4f1ff","theme_color":"#7c6cf0",',
    '"icons":[{"src":"icon.svg","sizes":"any","type":"image/svg+xml","purpose":"any"}]}'))
  ecrire("sw.js", paste0(
    "self.addEventListener('install',function(e){self.skipWaiting();});\n",
    "self.addEventListener('activate',function(e){e.waitUntil(self.clients.claim());});\n",
    "self.addEventListener('fetch',function(e){if(e.request.method!=='GET')return;",
    "e.respondWith(fetch(e.request).catch(function(){return new Response(",
    "'<h3 style=\"font-family:sans-serif;text-align:center;margin-top:30vh\">",
    "Hors ligne : reconnecte-toi au serveur</h3>',",
    "{headers:{'Content-Type':'text/html; charset=utf-8'}});}));});"))
  ecrire("icon.svg", paste0(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">',
    '<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">',
    '<stop offset="0" stop-color="#7c6cf0"/><stop offset="1" stop-color="#4fc3b5"/>',
    '</linearGradient></defs><rect width="512" height="512" rx="112" fill="url(#g)"/>',
    '<polygon points="256,128 440,210 256,292 72,210" fill="#fff"/>',
    '<path d="M150 255v78c0 22 47 52 106 52s106-30 106-52v-78l-106 48z" fill="#fff" opacity=".92"/>',
    '<rect x="420" y="215" width="14" height="110" rx="7" fill="#fff"/></svg>'))
}
try(ecrire_pwa(), silent = TRUE)

# =====================================================================
# Cache disque (évite de relancer Playwright pour une requête déjà faite)
# =====================================================================
CACHE_FILE <- file.path(APP_DIR, "cache_orientation.rds")
cache_lire <- function() {
  if (!file.exists(CACHE_FILE)) return(list())
  tryCatch(readRDS(CACHE_FILE), error = function(e) list())
}
cache_get <- function(cle, ttl_h) {
  c <- cache_lire()[[cle]]
  if (is.null(c)) return(NULL)
  age <- as.numeric(difftime(Sys.time(), c$t, units = "hours"))
  if (is.na(age) || age > ttl_h) return(NULL)
  c$v
}
cache_set <- function(cle, valeur) {
  c <- cache_lire()
  c[[cle]] <- list(t = Sys.time(), v = valeur)
  tryCatch(saveRDS(c, CACHE_FILE), error = function(e) NULL)
}
cache_del <- function(cle) {
  c <- cache_lire()
  c[[cle]] <- NULL
  tryCatch(saveRDS(c, CACHE_FILE), error = function(e) NULL)
}

# =====================================================================
# Playwright — exécuté dans un processus R séparé (callr::r_bg)
# Fonctions autonomes : tout est chargé à l'intérieur.
# =====================================================================

# 1) Filières d'une série du BAC
scraper_filieres <- function(serie) {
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
  page$set_default_timeout(30000)
  
  # Bloque images / polices / médias : chargement bien plus rapide
  try({
    py_run_string(paste0(
      "def bloquer_res(route):\n",
      "    if route.request.resource_type in ('image','media','font'):\n",
      "        route.abort()\n",
      "    else:\n",
      "        route.continue_()\n"))
    page$route("**/*", py$bloquer_res)
  }, silent = TRUE)
  
  page$goto("https://bac.mesrs-ci.net/option/3",
            wait_until = "domcontentloaded", timeout = 60000)
  page$wait_for_selector("#serie_select")
  page$locator("#serie_select")$select_option(label = serie)
  page$wait_for_selector(".op-btn", state = "visible")
  page$locator(".op-btn")$click()
  page$wait_for_selector(".nm span", state = "visible")
  
  lire <- function() {
    d <- unlist(page$locator(".nm span")$all_inner_texts())
    d <- trimws(d)
    unique(d[nzchar(d)])
  }
  # Lecture dès que la liste est stable (au lieu d'un délai fixe)
  data <- lire()
  for (i in 1:6) {
    page$wait_for_timeout(250)
    nouveau <- lire()
    if (identical(nouveau, data)) break
    data <- nouveau
  }
  if (length(data) == 0) stop("Aucune filière trouvée pour cette série.")
  data
}

# 2) Une tentative Gemini (les relances sont gérées côté serveur Shiny)
interroger_gemini <- function(filiere, prompt) {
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
  
  context <- browser$new_context(locale = "fr-FR")
  page <- context$new_page()
  page$set_default_timeout(30000)
  
  try({
    py_run_string(paste0(
      "def bloquer_res(route):\n",
      "    if route.request.resource_type in ('image','media','font'):\n",
      "        route.abort()\n",
      "    else:\n",
      "        route.continue_()\n"))
    page$route("**/*", py$bloquer_res)
  }, silent = TRUE)
  
  page$goto("https://gemini.google.com/app?hl=fr",
            wait_until = "domcontentloaded", timeout = 60000)
  
  page$wait_for_selector("rich-textarea.text-input-field_textarea",
                         state = "visible", timeout = 45000)
  editable <- page$locator("rich-textarea.text-input-field_textarea")$
    locator('[contenteditable="true"], .ql-editor')$first
  editable$wait_for(state = "visible", timeout = 15000)
  editable$click()
  editable$fill(paste0(prompt, filiere))
  page$wait_for_timeout(500)
  
  envoye <- tryCatch({
    page$get_by_role("button", name = "Envoyer un message")$click(timeout = 6000)
    TRUE
  }, error = function(e) FALSE)
  if (!envoye) editable$press("Enter")
  
  lire <- function() {
    blocs <- page$locator('[data-test-id="code-content"]')
    if (blocs$count() > 0) return(trimws(blocs$last$inner_text()))
    msgs <- page$locator("message-content")
    if (msgs$count() > 0) return(trimws(msgs$last$inner_text()))
    ""
  }
  en_cours <- function() {
    tryCatch(
      page$locator('button[aria-label*="Arrêter"], button[aria-label*="Stop"]')$count() > 0,
      error = function(e) FALSE)
  }
  signal_erreur <- function(txt) {
    t <- tolower(txt)
    if (nchar(t) > 500) return(FALSE)
    motifs <- c("une erreur s'est produite", "something went wrong",
                "quelque chose s'est mal passé", "impossible de répondre",
                "réessayer plus tard", "try again later")
    any(vapply(motifs, function(m) grepl(m, t, fixed = TRUE), logical(1)))
  }
  
  precedent <- ""
  stable <- 0
  debut <- Sys.time()
  repeat {
    Sys.sleep(1.5)
    t <- as.numeric(difftime(Sys.time(), debut, units = "secs"))
    actuel <- tryCatch(lire(), error = function(e) "")
    
    if (nzchar(actuel) && signal_erreur(actuel))
      stop("Gemini a renvoyé une erreur.")
    
    if (nzchar(actuel) && identical(actuel, precedent) && !en_cours()) {
      stable <- stable + 1
    } else {
      stable <- 0
    }
    precedent <- actuel
    if (stable >= 2) break
    if (!nzchar(actuel) && t > 45) stop("Aucune réponse de Gemini après 45 s.")
    if (t > 110) break
  }
  
  if (nchar(precedent) < 150) stop("Réponse Gemini vide ou trop courte.")
  precedent
}

# =====================================================================
# Interface (mobile-first, clair/sombre automatique)
# =====================================================================
CSS <- r"---(
:root{--bg1:#f4f1ff;--bg2:#e4f5f1;--card:rgba(255,255,255,.75);--txt:#2b2a3a;--mut:#7a7890;
--acc:#7c6cf0;--acc2:#4fc3b5;--bord:rgba(124,108,240,.16);--shadow:0 10px 30px rgba(80,70,160,.12)}
@media (prefers-color-scheme:dark){:root{--bg1:#15142b;--bg2:#0e2430;--card:rgba(255,255,255,.07);
--txt:#eceaf8;--mut:#a5a2c4;--bord:rgba(255,255,255,.10);--shadow:0 10px 30px rgba(0,0,0,.35)}}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html,body{margin:0;min-height:100%;color:var(--txt);
font-family:'Inter',system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;
background:linear-gradient(160deg,var(--bg1),var(--bg2)) fixed;-webkit-font-smoothing:antialiased}
.container-fluid{padding:0!important}
.app{max-width:620px;margin:0 auto;padding:0 16px calc(32px + env(safe-area-inset-bottom))}
.top{position:sticky;top:0;z-index:5;padding:calc(14px + env(safe-area-inset-top)) 0 10px;
backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px);
background:linear-gradient(var(--bg1),transparent)}
.brand{display:flex;align-items:center;gap:12px;margin-bottom:12px}
.logo{width:44px;height:44px;border-radius:14px;display:grid;place-items:center;font-size:22px;
background:linear-gradient(135deg,var(--acc),var(--acc2));box-shadow:var(--shadow)}
.ttl h1{margin:0;font-size:20px;font-weight:700;letter-spacing:-.3px}
.ttl p{margin:2px 0 0;font-size:12.5px;color:var(--mut)}
.chips{display:flex;gap:8px;overflow-x:auto;padding:2px 0 8px;scrollbar-width:none}
.chips::-webkit-scrollbar{display:none}
.chip{flex:0 0 auto;border:1px solid var(--bord);background:var(--card);color:var(--txt);
border-radius:999px;padding:9px 18px;font:600 14px inherit;cursor:pointer;transition:.18s}
.chip.on{background:linear-gradient(135deg,var(--acc),var(--acc2));color:#fff;border-color:transparent;
box-shadow:0 6px 16px rgba(124,108,240,.35);transform:translateY(-1px)}
.search input{width:100%;border:1px solid var(--bord);background:var(--card);color:var(--txt);
border-radius:14px;padding:12px 16px;font:500 15px inherit;outline:none}
.search input:focus{border-color:var(--acc);box-shadow:0 0 0 3px rgba(124,108,240,.18)}
.count{display:flex;justify-content:space-between;align-items:center;margin:14px 4px 8px;
font-size:12.5px;color:var(--mut)}
.count a{color:var(--acc);font-weight:600;text-decoration:none}
.fcard{display:flex;align-items:center;gap:12px;padding:14px;margin-bottom:10px;border-radius:18px;
background:var(--card);border:1px solid var(--bord);box-shadow:var(--shadow);cursor:pointer;
transition:transform .15s,box-shadow .15s;animation:rise .35s both}
.fcard:active{transform:scale(.98)}
.fi{width:38px;height:38px;border-radius:12px;display:grid;place-items:center;flex:0 0 auto;
background:linear-gradient(135deg,rgba(124,108,240,.18),rgba(79,195,181,.18))}
.ft{flex:1;font-weight:600;font-size:15px;line-height:1.3}
.chev{color:var(--mut);font-size:22px}
.empty{text-align:center;color:var(--mut);padding:60px 20px}
.empty .big{font-size:56px;margin-bottom:8px}
.skel{height:66px;border-radius:18px;margin-bottom:10px;
background:linear-gradient(90deg,var(--card),rgba(124,108,240,.14),var(--card));
background-size:200% 100%;animation:sh 1.2s infinite}
.status{display:flex;align-items:center;gap:10px;justify-content:center;margin:14px 0;
color:var(--mut);font-size:13px}
.spin{width:18px;height:18px;border-radius:50%;border:3px solid var(--bord);
border-top-color:var(--acc);animation:rot .8s linear infinite}
.spin.big{width:46px;height:46px;border-width:5px}
.sheet{position:fixed;inset:0;z-index:20;overflow-y:auto;animation:up .28s ease both;
background:linear-gradient(160deg,var(--bg1),var(--bg2))}
.sheet-in{max-width:620px;margin:0 auto;padding:0 16px calc(40px + env(safe-area-inset-bottom))}
.bar{position:sticky;top:0;display:flex;align-items:center;gap:10px;
padding:calc(12px + env(safe-area-inset-top)) 0 12px;
backdrop-filter:blur(16px);-webkit-backdrop-filter:blur(16px)}
.back{border:1px solid var(--bord);background:var(--card);color:var(--txt);border-radius:12px;
padding:8px 14px;font:600 14px inherit;cursor:pointer}
.btitle{font-weight:700;font-size:15px;flex:1;line-height:1.25}
.card{background:var(--card);border:1px solid var(--bord);border-radius:22px;padding:22px 20px;
box-shadow:var(--shadow);margin-top:8px}
.rep h2{text-align:center;margin:0 0 16px;font-size:19px;line-height:1.35;font-weight:700;
background:linear-gradient(135deg,var(--acc),var(--acc2));-webkit-background-clip:text;
background-clip:text;color:transparent}
.rep-text{white-space:pre-wrap;text-align:justify;font-size:16px;line-height:1.7;hyphens:auto}
.actions{display:flex;gap:10px;margin-top:14px;flex-wrap:wrap}
.brand{justify-content:center}
.ttl{text-align:center}
.ft{text-align:center}
.btn-soft,.actions button{flex:1;min-width:110px;border:1px solid var(--bord)!important;
background:var(--card)!important;color:var(--txt)!important;border-radius:14px!important;
padding:12px 14px!important;font:600 14px inherit!important;box-shadow:none!important;cursor:pointer}
.btn-main{background:linear-gradient(135deg,var(--acc),var(--acc2))!important;color:#fff!important;
border-color:transparent!important}
.loading{text-align:center;padding:70px 20px}
.loading .l1{font-weight:700;font-size:17px;margin:22px 0 6px}
.loading .l2{color:var(--mut);font-size:13px;margin:0}
.loading .spin{margin:0 auto}
.err{text-align:center}.err .big{font-size:44px}
.toast{position:fixed;left:50%;bottom:calc(28px + env(safe-area-inset-bottom));z-index:50;
transform:translateX(-50%);background:#2b2a3a;color:#fff;padding:10px 18px;border-radius:999px;
font-size:13px;opacity:0;pointer-events:none;transition:.25s}
.toast.on{opacity:1}
@keyframes rot{to{transform:rotate(360deg)}}
@keyframes sh{to{background-position:-200% 0}}
@keyframes up{from{transform:translateY(24px);opacity:0}to{transform:none;opacity:1}}
@keyframes rise{from{transform:translateY(10px);opacity:0}to{transform:none;opacity:1}}
)---"

JS <- r"---(
function toast(m){var t=document.getElementById('toast');if(!t)return;t.textContent=m;
t.classList.add('on');setTimeout(function(){t.classList.remove('on')},1800)}
function norm(s){return s.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g,'')}
document.addEventListener('click',function(e){
  var c=e.target.closest('.fcard');
  if(c){history.pushState({d:1},'');
    Shiny.setInputValue('filiere_click',{v:c.dataset.f,n:Math.random()},{priority:'event'});return}
  var s=e.target.closest('.chip');
  if(s){document.querySelectorAll('.chip').forEach(function(x){x.classList.remove('on')});
    s.classList.add('on');var q=document.getElementById('q');if(q)q.value='';
    Shiny.setInputValue('serie_click',{v:s.dataset.s,n:Math.random()},{priority:'event'});return}
  if(e.target.closest('#btn-retour')){
    if(history.state&&history.state.d){history.back()}
    else{Shiny.setInputValue('retour',Math.random(),{priority:'event'})}return}
  if(e.target.closest('#btn-copy')){
    var r=document.getElementById('rep-card');
    if(r&&navigator.clipboard){navigator.clipboard.writeText(r.innerText).then(function(){toast('Copié ✓')})}return}
  if(e.target.closest('#btn-share')){
    var r2=document.getElementById('rep-card');
    if(r2&&navigator.share){navigator.share({title:'Orientation BAC',text:r2.innerText})}
    else if(r2&&navigator.clipboard){navigator.clipboard.writeText(r2.innerText);toast('Copié ✓')}return}
});
document.addEventListener('input',function(e){
  if(e.target.id!=='q')return;var v=norm(e.target.value);
  document.querySelectorAll('.fcard').forEach(function(c){
    c.style.display=norm(c.dataset.f).indexOf(v)>-1?'':'none'})});
window.addEventListener('popstate',function(){
  Shiny.setInputValue('retour',Math.random(),{priority:'event'})});
if('serviceWorker' in navigator){window.addEventListener('load',function(){
  navigator.serviceWorker.register('sw.js').catch(function(){})})}
)---"

ui <- fluidPage(
  title = "Orientation BAC",
  tags$head(
    tags$meta(name = "viewport",
              content = "width=device-width, initial-scale=1, viewport-fit=cover"),
    tags$meta(name = "theme-color", content = "#7c6cf0"),
    tags$meta(name = "apple-mobile-web-app-capable", content = "yes"),
    tags$meta(name = "mobile-web-app-capable", content = "yes"),
    tags$meta(name = "apple-mobile-web-app-title", content = "Orientation"),
    tags$meta(name = "apple-mobile-web-app-status-bar-style", content = "black-translucent"),
    tags$link(rel = "manifest", href = "manifest.webmanifest"),
    tags$link(rel = "icon", href = "icon.svg", type = "image/svg+xml"),
    tags$link(rel = "apple-touch-icon", href = "icon.svg"),
    tags$link(rel = "stylesheet",
              href = "https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&display=swap"),
    tags$style(HTML(CSS)),
    tags$script(HTML(JS))
  ),
  div(class = "app",
      div(class = "top",
          div(class = "brand", style = "text-align:center;justify-content:center;",
              div(class = "logo", "\U0001F393"),
              div(class = "ttl", tags$h1("Orientation BAC", style = "text-align:center;justify-content:center;"),
                  tags$p("Débouchés par filière en Cote d'Ivoire", style = "text-align:center;justify-content:center;"), style = "text-align:center;justify-content:center;")),
          div(class = "chips",
              lapply(SERIES, function(s)
                tags$button(type = "button", class = "chip", `data-s` = s, s))),
          div(class = "search",
              tags$input(id = "q", type = "search", autocomplete = "off",
                         placeholder = "Filtrer les filières…"))
      ),
      uiOutput("liste"),
      uiOutput("detail")
  ),
  div(id = "toast", class = "toast")
)

# =====================================================================
# Serveur
# =====================================================================
server <- function(input, output, session) {
  
  st <- reactiveValues(
    serie = NULL, filieres = NULL, err_liste = NULL,
    vue = "liste", cible = NULL, reponse = NULL, erreur = NULL,
    busy = NULL, info = ""
  )
  job <- new.env()    # état du processus en cours (non réactif)
  job$proc <- NULL; job$pending <- NULL
  
  tuer <- function() {
    p <- job$proc
    if (!is.null(p) && p$is_alive()) try(p$kill(), silent = TRUE)
    job$proc <- NULL
    job$pending <- NULL
  }
  session$onSessionEnded(function() tuer())
  
  demarrer <- function(type, args, essai = 1) {
    tuer()
    fn <- if (type == "filieres") scraper_filieres else interroger_gemini
    job$proc  <- callr::r_bg(fn, args = args, supervise = TRUE)
    job$type  <- type
    job$args  <- args
    job$debut <- Sys.time()
    job$essai <- essai
    job$max   <- if (type == "filieres") MAX_FILIERE else MAX_GEMINI
    job$delai <- if (type == "filieres") 90 else 130
    st$busy <- type
    st$info <- if (essai == 1) "Connexion en cours…" else
      sprintf("Nouvelle tentative %d/%d…", essai, job$max)
  }
  
  echec <- function(msg) {
    type <- job$type; args <- job$args; essai <- job$essai; max <- job$max
    tuer()
    if (essai < max) {
      # Relance automatique après une courte pause (2 s, 3 s, 4 s…)
      job$pending <- list(at = Sys.time() + 1 + essai, type = type,
                          args = args, essai = essai + 1)
      st$info <- sprintf("Échec (%d/%d) — nouvelle tentative…", essai, max)
    } else {
      st$busy <- NULL
      if (type == "filieres") st$err_liste <- msg else st$erreur <- msg
    }
  }
  
  # ---- Surveillance des processus en arrière-plan (UI jamais bloquée) ----
  observe({
    invalidateLater(500, session)
    pe <- job$pending
    if (!is.null(pe)) {
      if (Sys.time() >= pe$at) {
        job$pending <- NULL
        demarrer(pe$type, pe$args, pe$essai)
      }
      return()
    }
    p <- job$proc
    if (is.null(p)) return()
    
    if (p$is_alive()) {
      if (as.numeric(difftime(Sys.time(), job$debut, units = "secs")) > job$delai)
        echec("Délai dépassé.")
      return()
    }
    
    res <- tryCatch(p$get_result(), error = function(e) e)
    type <- job$type
    if (inherits(res, "error")) {
      echec(conditionMessage(res))
      return()
    }
    job$proc <- NULL
    st$busy <- NULL
    if (type == "filieres") {
      st$filieres <- res
      st$err_liste <- NULL
      cache_set(paste0("filieres::", st$serie), res)
    } else {
      st$reponse <- res
      st$erreur <- NULL
      cache_set(paste0("gemini::", st$cible), res)
    }
  })
  
  charger_serie <- function(serie, forcer = FALSE) {
    st$serie <- serie
    st$vue <- "liste"
    st$err_liste <- NULL
    cle <- paste0("filieres::", serie)
    if (forcer) cache_del(cle)
    c <- if (forcer) NULL else cache_get(cle, TTL_FILIERE)
    if (!is.null(c)) {
      tuer(); st$busy <- NULL; st$filieres <- c
    } else {
      st$filieres <- NULL
      demarrer("filieres", list(serie))
    }
  }
  
  charger_gemini <- function(filiere, forcer = FALSE) {
    st$cible <- filiere
    st$vue <- "detail"
    st$reponse <- NULL
    st$erreur <- NULL
    cle <- paste0("gemini::", filiere)
    if (forcer) cache_del(cle)
    c <- if (forcer) NULL else cache_get(cle, TTL_GEMINI)
    if (!is.null(c)) {
      tuer(); st$busy <- NULL; st$reponse <- c
    } else {
      demarrer("gemini", list(filiere, PROMPT_GEMINI))
    }
  }
  
  # ---- Événements ----
  observeEvent(input$serie_click,    charger_serie(input$serie_click$v))
  observeEvent(input$actualiser,     { req(st$serie); charger_serie(st$serie, TRUE) })
  observeEvent(input$retry_serie,    { req(st$serie); charger_serie(st$serie, TRUE) })
  observeEvent(input$filiere_click,  charger_gemini(input$filiere_click$v))
  observeEvent(input$regenerer,      { req(st$cible); charger_gemini(st$cible, TRUE) })
  observeEvent(input$reessayer,      { req(st$cible); charger_gemini(st$cible, TRUE) })
  observeEvent(input$retour, {
    if (identical(st$busy, "gemini")) { tuer(); st$busy <- NULL }
    st$vue <- "liste"
  })
  
  # ---- Liste des filières ----
  output$liste <- renderUI({
    if (identical(st$busy, "filieres")) {
      return(div(class = "list",
                 div(class = "status", div(class = "spin"), span(st$info)),
                 lapply(1:6, function(i) div(class = "skel"))))
    }
    if (!is.null(st$err_liste)) {
      return(div(class = "card err",
                 div(class = "big", "\U0001F614"),
                 tags$p("Impossible de charger les filières."),
                 tags$p(style = "color:var(--mut);font-size:13px", st$err_liste),
                 actionButton("retry_serie", "Réessayer", class = "btn-soft btn-main")))
    }
    f <- st$filieres
    if (is.null(f)) {
      return(div(class = "empty", div(class = "big", "\U0001F4DA"),
                 tags$p("Choisis ta série du BAC pour découvrir les filières universitaires.", style = "text-align:center; justify-content:center;")))
    }
    tagList(
      div(class = "count",
          span(sprintf("%d filières \u00B7 série %s", length(f), st$serie)),
          actionLink("actualiser", "\u21BB Actualiser")),
      lapply(seq_along(f), function(i)
        tags$div(class = "fcard", `data-f` = f[i],
                 style = sprintf("animation-delay:%dms", min(i, 12) * 25),
                 div(class = "fi", style = "text-align:center;", "\U0001F393"),
                 div(class = "ft", style = "text-align:center;", f[i]),
                 div(class = "chev", style = "text-align:center;", "\u203A")))
    )
  })
  
  # ---- Détail (réponse Gemini) ----
  output$detail <- renderUI({
    if (!identical(st$vue, "detail")) return(NULL)
    
    corps <- if (!is.null(st$reponse)) {
      texte  <- st$reponse
      lignes <- trimws(strsplit(texte, "\n", fixed = TRUE)[[1]])
      lignes <- lignes[nzchar(lignes)]
      if (length(lignes) > 1 && nchar(lignes[1]) < 160) {
        titre <- gsub("^[#*[:space:]]+|[#*[:space:]]+$", "", lignes[1])
        txt   <- paste(lignes[-1], collapse = "\n\n")
      } else {
        titre <- st$cible
        txt   <- texte
      }
      tagList(
        div(id = "rep-card", class = "card rep",
            tags$h2(titre), div(class = "rep-text", txt)),
        div(class = "actions",
            tags$button(id = "btn-copy", type = "button", "\U0001F4CB Copier"),
            tags$button(id = "btn-share", type = "button", "\u2197 Partager"),
            actionButton("regenerer", "\u21BB Régénérer")))
    } else if (!is.null(st$erreur)) {
      div(class = "card err",
          div(class = "big", "\U0001F614"),
          tags$p("n'a pas pu répondre après plusieurs tentatives."),
          tags$p(style = "color:var(--mut);font-size:13px", st$erreur),
          actionButton("reessayer", "Réessayer", class = "btn-soft btn-main"))
    } else {
      div(class = "card loading",
          div(class = "spin big"),
          tags$p(class = "l1", "analyse de la filière…"),
          tags$p(class = "l2", st$info))
    }
    
    div(class = "sheet",
        div(class = "sheet-in",
            div(class = "bar",
                tags$button(id = "btn-retour", type = "button", class = "back", "\u2039 Retour"),
                div(class = "btitle", st$cible)),
            corps))
  })
}

shinyApp(ui = ui, server = server)