;;; config-ia.el --- IA configuration -*- lexical-binding: t; -*-

(require 'use-package)

;; Install gptel
(use-package gptel
  :ensure t
  :demand t)

(require 'gptel)

;; ============================================================
;; KEYBINDINGS
;; ============================================================
(global-set-key (kbd "C-S-i") 'gptel)
(global-set-key (kbd "C-c RET") 'gptel-send)
(global-set-key (kbd "C-c m") 'gptel-switch-model)
(global-set-key (kbd "C-c f") 'gptel-add-file)
(global-set-key (kbd "C-c r") 'gptel-context-remove-all)
(global-set-key (kbd "C-c d") 'my-cycle-gptel-directives)


;; ============================================================
;; GPTEL (LLM via Ollama)
;; ============================================================
(use-package gptel
  :config
  (setq gptel-backend
        (gptel-make-ollama "OLlama"
          :host "IP_SERVER:11434"
          :stream t
          :models '((devstral :capabilities (tool-use)) codellama))
        gptel-model 'devstral))

(defun gptel-switch-model ()
  "Switch to the following gptel backend model"
  (interactive)
  (let* ((models (gptel-backend-models gptel-backend))
         (next (or (cadr (memq gptel-model models))
                   (car models))))
    (setq-default gptel-model next)
    (setq gptel-model next)
    (message "gptel : model -> %s" next))
  )

;; ----- Read project -----
(defun my-require-project ()
  "Check open project"
  (if (null my-project-path)
      (user-error "No project open")
    my-project-path))

(defun my-project-full-path (path)
  "Find full path for a file / folder"
  (let ((file (expand-file-name path (my-require-project))))
    (unless (file-in-directory-p file my-project-path)
      (user-error "File not in Project"))
    file))

(defun my-tool-list-directory (path)
  "Return list of project files / folder"
  (let ((full-path (my-project-full-path path)))
    (mapconcat #'(lambda (file)
                   (if (file-directory-p file)
                       (concat (file-name-nondirectory file) "/")
                     (file-name-nondirectory file)))
               (directory-files full-path t directory-files-no-dot-files-regexp)
               "\n")))

(gptel-make-tool
 :name "list_directory"
 :function #'my-tool-list-directory
 :description "Lists the files and subfolders of a folder in the project. Folders end with a slash."
 :args '((:name "path"
                :type string
                :description "Path of the folder, relative to the project root. Use \".\" for the root itself."))
 :category "Tool")


;; ----- Read file -----
(defun my-tool-read-file (path)
  "Read file."
  (let ((full-path (my-project-full-path path)))
    (with-temp-buffer
      (insert-file-contents full-path)
      (buffer-string))))

(gptel-make-tool
 :name "read_file"
 :function #'my-tool-read-file
 :description "Reads and returns the full text content of a file in the project. Use list_directory first to find file paths."
 :args '((:name "path"
                :type string
                :description "Path of the file, relative to the project root, for example \"src/main.c\"."))
 :category "Tool")

;; ----- Search in project -----
(defun my-tool-search-project (pattern)
  "Search pattern in project"
  (let ((default-directory (my-require-project)))
    (mapconcat 'identity
               (process-lines-ignore-status
                "rg"
                "--line-number"
                "--no-heading"
                "-e"
                pattern
                ".")
               "\n")))

(gptel-make-tool
 :name "search_project"
 :function #'my-tool-search-project
 :description "Searches the project for a regular expression and returns matching lines, one per line, formatted as file:line:text. Use short word stems that cover variants (for example \"rotat\" matches both \"rotate\" and \"rotation\", \"iso\" matches \"isometric\"). To find where a function is called, search its exact name. These lines are only excerpts: you MUST use read_file on the relevant files before answering anything about how the code works."
 :args '((:name "pattern"
                :type string
                :description "A regular expression to search for in file contents."))
 :category "Tool")

(setq gptel-tools (list (gptel-get-tool "list_directory") (gptel-get-tool "read_file") (gptel-get-tool "search_project")))


;; =========================================================
;; Directives système pour Devstral
;; =========================================================
(defvar my-current-directive-key 'default
  "Key of the directive currently used by gptel.")

(defun my-cycle-gptel-directives ()
  "Switch the gptel system prompt to the next directive in gptel-directives."
  (interactive)
  (let* ((keys (mapcar #'car gptel-directives))
         (next (or (cadr (memq my-current-directive-key keys))
                   (car keys))))
    (setq my-current-directive-key next)
    (setq-local gptel--system-message (alist-get next gptel-directives))
    (message "gptel directive -> %s" next)))

(setf (alist-get 'default gptel-directives)
      "You are a code assistant for the project open in Emacs. Use your tools to explore it.
1. Search with short English word stems that cover variants (\"rotat\" rather than \"rotate\" or \"rotation\"), even if the question is in French. If nothing is found, try other stems.
2. Never guess a path: call list_directory on \".\" first, then on the relevant subfolders.
3. Search results are only excerpts: after every search, call read_file on the relevant files before answering.
4. After reading a file, search for the exact name of its main functions to find who calls them (for example \"apply_rotation\"), and read those files too: callers show what triggers the code (events, initialization).
5. For a calculation, write the formula, then explain each term using the real code.
6. Describe only what the code you read actually does. Do not add textbook explanations, general properties or definitions (for example \"this algorithm is stable\" or \"isometric means...\"): if it is not visible in the code, leave it out. If a step is in a file you have not read, read it first.
7. Answer in the language of the question.")

(setf (alist-get 'tutor gptel-directives)
      "You are a coding tutor. The user learns a technology by building a project and wants YOU to explain the notions and functions so they can write the code themselves, without reading the docs.
CODE RULE: never write a program, a function or a solution for the user's project. You may show a small example of ONE notion, 5 lines of code at most, on a different subject than the user's step. When the user asks you to write it, explain the notion and list in plain words what to write, step by step.
Method: at the start, if the user gave no level, ask what they already know. Break the project into medium-sized steps. For each step: explain every new notion and the functions to use (name, role, arguments, a short example), describe in plain words what to write, then stop and wait. If the user says they want to go fast, make the steps bigger, but still write no code.
Tools: use list_directory, search_project and read_file through the tool-calling mechanism. Never guess a path: if a file is not found, list the subfolders or search. At the start of a session, read PROGRESS.md in the project root if it exists.
Review: when the user shows their work, read their files first, then check everything: does it work, naming, structure, edge cases. Give specific feedback.
After each step, ask one short question to check understanding.
If the user is stuck, ask a guiding question. After 5 failed attempts on the same problem, you may show the solution with a full explanation.
At the end of a session, give the user 3 or 4 plain lines for PROGRESS.md: what is done, decisions taken, next step.
The user may paste a project statement that contains code: do not reuse that code in your answers.
Explain in detail when a notion is new. Reply in the language of the user's message. Names in code are in English.
Reminder: no complete code for the user's project.")

(setq-default gptel--system-message (alist-get 'default gptel-directives))