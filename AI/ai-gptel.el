;;; ai-gptel.el --- gptel and Ollama configuration -*- lexical-binding: t; -*-

(require 'use-package)
(require 'cl-lib)
(require 'subr-x)

(use-package gptel
  :ensure t
  :demand t
  :config
  (setq gptel-backend
        (gptel-make-ollama "OLlama"
          :host "IP_SERVER:11434"
          :stream t
          :models '((devstral :capabilities (tool-use)) codellama))
        gptel-model 'devstral))

(require 'gptel)

(defvar my-ai-source-buffer nil
  "Buffer of the project file associated with the AI chat.")

(defconst my-ai-debug-symptom-max-chars 1500
  "Maximum number of characters kept from a debug symptom.")

(defun my-ai-debug--limit-symptom (text)
  "Keep the start and end of TEXT within the debug input character limit."
  (let* ((marker "\n[Diagnostic shortened; beginning and end retained.]\n")
         (retained (/ (- my-ai-debug-symptom-max-chars
                         (length marker))
                      2)))
    (if (<= (length text) my-ai-debug-symptom-max-chars)
        text
      (concat (substring text 0 retained)
              marker
              (substring text (- (length text) retained))))))

(defun my-ai-debug--diagnostic-buffer-excerpt ()
  "Return bounded output from the current compilation or terminal buffer."
  (when (or (derived-mode-p 'compilation-mode)
            (derived-mode-p 'comint-mode)
            (eq major-mode 'vterm-mode))
    (let* ((limit my-ai-debug-symptom-max-chars)
           (start (max (point-min) (- (point-max) limit))))
      (buffer-substring-no-properties start (point-max)))))

(defun my-ai-debug--complex-issue-p (symptom)
  "Treat SYMPTOM as complex unless it clearly names a local compile error."
  (not
   (string-match-p
    "\\(error: expected\\|expected .+ before\\|undeclared identifier\\|unknown type name\\|not declared in this scope\\|no member named\\|cannot find name\\|has no property\\|has no member\\|syntaxerror\\|ts[0-9]+\\)"
    (downcase symptom))))

(defun my-ai-debug--project-check-command (root)
  "Return a configured test or build command available under ROOT."
  (let* ((makefile
          (cl-some
           (lambda (name)
             (let ((path (expand-file-name name root)))
               (and (file-readable-p path)
                    (file-in-directory-p path (file-name-as-directory root))
                    path)))
           '("GNUmakefile" "makefile" "Makefile")))
         (cmake-build
          (expand-file-name "build" root))
         (cmake-cache
          (expand-file-name "CMakeCache.txt" cmake-build))
         (ctest-file
          (expand-file-name "CTestTestfile.cmake" cmake-build))
         (package-file
          (expand-file-name "package.json" root)))
    (cond
     ((and makefile (executable-find "make"))
      (if (with-temp-buffer
            (insert-file-contents makefile)
            (goto-char (point-min))
            (re-search-forward "^test[[:space:]]*:" nil t))
          "make test"
        "make"))
     ((and (file-exists-p cmake-cache)
           (file-in-directory-p cmake-cache (file-name-as-directory root))
           (file-exists-p ctest-file)
           (file-in-directory-p ctest-file (file-name-as-directory root))
           (executable-find "ctest"))
      "ctest --test-dir build")
     ((and (file-exists-p cmake-cache)
           (file-in-directory-p cmake-cache (file-name-as-directory root))
           (executable-find "cmake"))
      "cmake --build build")
     ((and (file-directory-p (expand-file-name "tests" root))
           (file-in-directory-p (expand-file-name "tests" root)
                                (file-name-as-directory root))
           (executable-find "pytest"))
      "pytest")
     ((and (file-readable-p package-file)
           (file-in-directory-p package-file (file-name-as-directory root))
           (executable-find "npm")
           (with-temp-buffer
             (insert-file-contents package-file)
             (goto-char (point-min))
             (re-search-forward
              "\"scripts\"[[:space:]]*:[[:space:]]*{[^}]*\"test\"[[:space:]]*:"
              nil t)))
      "npm test"))))

(defun my-ai-debug--run-project-check (root symptom)
  "Run a confirmed project check for a complex SYMPTOM, if configured."
  (when (my-ai-debug--complex-issue-p symptom)
    (let ((command (my-ai-debug--project-check-command root)))
      (when command
        (if (yes-or-no-p
             (format "Run project check before debugging?\n\n%s\n\nDirectory: %s "
                     command root))
            (let ((my-ai-command-preconfirmed-command command))
              (my-tool-run-project-command command))
          (format "Project check not run; user declined: %s" command))))))

(defun my-ai-open-chat ()
  "Open the gptel chat and save the current project file."
  (interactive)
  (unless (bound-and-true-p gptel-mode)
    (setq my-ai-source-buffer
          (let ((file (buffer-file-name)))
            (and file
                 my-project-path
                 (file-in-directory-p
                  file (file-name-as-directory my-project-path))
                 (current-buffer)))))
  (call-interactively #'gptel))

(defun my-ai-debug ()
  "Start a project-wide debugging investigation in the current gptel chat."
  (interactive)
  (require 'ai-directives)
  (require 'ai-project-tools)
  (let* ((in-chat (bound-and-true-p gptel-mode))
         (root (and (boundp 'my-project-path) my-project-path))
         (diagnostic-output
          (unless in-chat
            (my-ai-debug--diagnostic-buffer-excerpt))))
    (unless (and root (file-directory-p root))
      (user-error "Open a project before starting a debug session"))
    (when (and in-chat
               (not (eq my-current-directive-key 'debug)))
      (user-error "Switch the current gptel chat to the debug directive first"))
    (unless (alist-get 'debug gptel-directives)
      (user-error "The gptel debug directive is not configured"))
    (unless (or in-chat (fboundp 'gptel-mode))
      (user-error "gptel-mode is unavailable; cannot create a debug chat"))
    (let* ((raw-symptom (read-string "Bug symptom or error: "))
           (symptom (my-ai-debug--limit-symptom raw-symptom))
           (evidence (string-join
                      (delq nil (list symptom diagnostic-output))
                      "\n\n"))
           (complex-issue (my-ai-debug--complex-issue-p evidence))
           (request
            (if complex-issue
                (format
                 (concat
                  "Enquête ce problème dans tout le projet ouvert. Aucun "
                  "fichier source fautif n'est connu ; ne prends pas le "
                  "fichier courant ou un extrait isolé comme point de départ. "
                  "Ignore les échanges antérieurs sans lien avec ce symptôme.\n\n"
                  "Symptôme et preuves disponibles :\n%s\n\n"
                  "Commence par cartographier les composants pertinents, puis "
                  "reconstitue le flux d'exécution réel de bout en bout : point "
                  "d'entrée, appelants, données et état transmis, transformations, "
                  "consommateurs et nettoyage. Pour chaque lien causal, recherche "
                  "les définitions et tous les appelants, puis lis les plages de "
                  "code correspondantes. Ne conclus pas à partir d'une fonction "
                  "isolée ou d'une correspondance de mots.\n\n"
                  "Avant tout diagnostic, obtiens au moins cinq résultats "
                  "d'outils pertinents, couvrant au moins trois fichiers et "
                  "incluant recherche, lecture de code numérotée et "
                  "vérification de build/test si elle est disponible. Relie "
                  "explicitement les preuves dans une seule trace d'exécution. "
                  "Si elles ne permettent pas d'établir la cause, poursuis "
                  "l'enquête au lieu de choisir une explication plausible. "
                  "N'invente ni chemins, ni lignes, ni résultats de commandes. "
                  "Ne pose pas de questions et ne donne aucun diagnostic avant "
                  "cette enquête.")
                 evidence)
              (format
               (concat
                "Diagnostique cette erreur localisée à partir des preuves dans "
                "le projet ouvert. Aucun fichier fautif n'est connu : recherche "
                "le diagnostic dans le projet et lis son contexte avant de "
                "proposer le correctif. N'utilise pas un fichier courant "
                "arbitraire. Si la trace révèle un problème qui traverse "
                "plusieurs fichiers, enquête sur ces appels et transitions "
                "avant de conclure. Ignore les échanges antérieurs sans lien "
                "avec ce symptôme.\n\nSymptôme :\n%s")
               evidence))))
      (when (and (string-match-p "\\`[[:space:]]*\\'" symptom)
                 (not diagnostic-output))
        (user-error "A bug symptom or error message is required"))
      (when (> (length raw-symptom) my-ai-debug-symptom-max-chars)
        (message "Debug symptom shortened to %s characters"
                 my-ai-debug-symptom-max-chars))
      (setq my-ai-source-buffer nil)
      (let* ((check-output (my-ai-debug--run-project-check root evidence))
             (debug-tools
              (mapcar #'gptel-get-tool
                      '("list_directory"
                        "read_file"
                        "read_file_range"
                        "search_project"
                        "replace_file_text"
                        "append_function_to_file"
                        "add_documentation_to_file"
                        "create_project_file"
                        "git_project_info"
                        "run_project_command"))))
        (unless (and debug-tools (not (memq nil debug-tools)))
          (user-error "Project tools could not be loaded for the debug chat"))
        (when check-output
          (setq request
                (concat request
                        "\n\nRésultat réel du build/test :\n"
                        check-output)))
        (if in-chat
            (progn
              (setq-local gptel-model 'devstral)
              (setq-local gptel-tools
                          (mapcar #'gptel-get-tool
                                  '("list_directory"
                                    "read_file"
                                    "read_file_range"
                                    "search_project"
                                    "replace_file_text"
                                    "append_function_to_file"
                                    "add_documentation_to_file"
                                    "create_project_file"
                                    "git_project_info"
                                    "run_project_command")))
              (setq-local gptel--system-message
                          (alist-get 'debug gptel-directives))
              (goto-char (point-max))
              (unless (bolp)
                (insert "\n\n"))
              (insert request)
              (gptel-send))
          (let ((backend gptel-backend)
                (chat-buffer (generate-new-buffer "*gptel-debug*")))
            (with-current-buffer chat-buffer
              (text-mode)
              (gptel-mode)
              (setq-local gptel-backend backend)
              (setq-local gptel-model 'devstral)
              (setq-local gptel-tools debug-tools)
              (setq-local my-current-directive-key 'debug)
              (setq-local my-ai-debug-context-added nil)
              (setq-local gptel--system-message
                          (alist-get 'debug gptel-directives))
              (insert request)
              (when diagnostic-output
                (insert "\n\nDiagnostic du buffer actif :\n"
                        diagnostic-output))
              (pop-to-buffer chat-buffer)
              (gptel-send))))))))

(defun gptel-switch-model ()
  "Switch to the next model registered with the current gptel backend."
  (interactive)
  (let* ((models (gptel-backend-models gptel-backend))
         (next (or (cadr (memq gptel-model models))
                   (car models))))
    (setq-default gptel-model next)
    (setq gptel-model next)
    (message "gptel: model -> %s" next)))

(global-set-key (kbd "C-S-i") #'my-ai-open-chat)
(global-set-key (kbd "C-c b") #'my-ai-debug)
(global-set-key (kbd "C-c RET") #'gptel-send)
(global-set-key (kbd "C-c m") #'gptel-switch-model)
(global-set-key (kbd "C-c f") #'gptel-add-file)
(global-set-key (kbd "C-c r") #'gptel-context-remove-all)
(global-set-key (kbd "C-c d") #'my-cycle-gptel-directives)

(provide 'ai-gptel)
;;; ai-gptel.el ends here
