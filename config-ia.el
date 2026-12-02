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
;; Buffer of the project file associated with the chat.
(defvar my-ai-source-buffer nil
  "Buffer of the project file associated with the AI chat.")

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

(global-set-key (kbd "C-S-i") #'my-ai-open-chat)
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
      (user-error "File is outside the project"))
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

;; Git output is capped to avoid sending an oversized diff to the model.
(defconst my-ai-git-max-diff-chars 12000
  "Maximum number of diff characters returned to the model.")

(defun my-tool-git-info (operation)
  "Return read-only Git information for the open project."
  (let* ((root (expand-file-name (my-require-project)))
         (output-buffer (generate-new-buffer " *my-ai-git-output*")))
    (unwind-protect
        (progn
          (when (file-remote-p root)
            (user-error "The Git tool does not support remote project directories"))
          (unless (file-directory-p root)
            (user-error "The open project directory does not exist: %s" root))
          (let ((check-status
                 (process-file "git" nil output-buffer nil
                               "-C" root "rev-parse" "--show-toplevel")))
            (unless (and (integerp check-status) (= check-status 0))
              (user-error "Git could not inspect the project directory: %s"
                          (with-current-buffer output-buffer
                            (buffer-string)))))
          (with-current-buffer output-buffer
            (erase-buffer))
          (let* ((args
                  (pcase operation
                    ("branch" '("branch" "--show-current"))
                    ("status" '("status" "--short" "--branch"))
                    ("diff" '("diff" "--no-ext-diff" "--unified=2" "HEAD" "--"))
                    ("log" '("log" "-5" "--oneline" "--decorate"))
                    ("commit" '("show" "-1" "--stat" "--oneline" "--decorate"))
                    (_ (user-error "Unknown Git operation: %s" operation))))
                 (status
                  (apply #'process-file "git" nil output-buffer nil
                         "-C" root args)))
            (unless (and (integerp status) (= status 0))
              (user-error "Git operation %s failed: %s"
                          operation
                          (with-current-buffer output-buffer
                            (buffer-string))))
            (let ((result
                   (with-current-buffer output-buffer
                     (buffer-string))))
              (if (and (equal operation "diff")
                       (> (length result) my-ai-git-max-diff-chars))
                  (concat
                   (substring result 0 my-ai-git-max-diff-chars)
                   "\n[Diff truncated to limit the context.]")
                (if (and (equal operation "diff")
                         (equal result ""))
                    "No changes relative to HEAD."
                  result)))))
      (when (buffer-live-p output-buffer)
        (kill-buffer output-buffer)))))

(gptel-make-tool
 :name "git_project_info"
 :function #'my-tool-git-info
 :description "Consults Git in the open project. The operation must be exactly one of: branch, status, diff, log, commit. This tool is read-only."
 :args '((:name "operation"
                :type string
                :description "Git information to retrieve: branch, status, diff, log, or commit."))
 :category "Git")

(setq gptel-tools
      (list (gptel-get-tool "list_directory")
            (gptel-get-tool "read_file")
            (gptel-get-tool "search_project")
            (gptel-get-tool "git_project_info")))

;; Project automatic context
(require 'cl-lib)

(defconst my-ai-context-max-files 3
  "Maximum number of files added automatically.")

(defconst my-ai-context-max-file-chars 4500
  "Maximum number of characters read from each file.")

(defconst my-ai-context-stop-words
  '("alors" "avec" "aussi" "dans" "depuis" "est-ce" "faire" "fait"
    "mais" "même" "pour" "pourquoi" "quand" "quelle" "quelles"
    "quels" "comment" "this" "that" "what" "when" "where" "which"
    "with" "from" "does" "have" "show" "tell" "explain" "please"
    "about" "code" "file" "fichier" "fonction" "function")
  "Common words that are not useful for locating files.")

(defun my-ai-context--keywords (text)
  "Extract up to eight useful words from TEXT to search for within the project."
  (let ((words (delete-dups
                (split-string (downcase text) "[^[:alnum:]_]+" t))))
    (setq words
          (cl-remove-if
           (lambda (word)
             (or (< (length word) 4)
                 (member word my-ai-context-stop-words)))
           words))
    (cl-subseq words 0 (min 8 (length words)))))

(defun my-ai-context--file-score (path words)
  "Count how many instances of the word ‘WORDS’ appear in the PATH."
  (cl-count-if
   (lambda (word)
     (string-match-p (regexp-quote word) (downcase path)))
   words))

(defun my-ai-context--find-files (text root)
  "Search ROOT for files containing the words in TEXT."
  (let ((words (my-ai-context--keywords text)))
    (when words
      (unless (executable-find "rg")
        (user-error "Automatic project context requires ripgrep (rg)"))
      (let ((output (generate-new-buffer " *my-ai-rg-output*")))
        (unwind-protect
            (let* ((default-directory (file-name-as-directory root))
                   (args
                    (append
                     '("--files-with-matches"
                       "--max-count" "1"
                       "--max-filesize" "1M"
                       "--no-messages"
                       "--glob" "!**/node_modules/**"
                       "--glob" "!**/vendor/**"
                       "--glob" "!**/dist/**"
                       "--glob" "!**/build/**"
                       "--glob" "!**/.env*"
                       "--glob" "!**/*.pem"
                       "--glob" "!**/*.key")
                     (cl-mapcan
                      (lambda (word)
                        (list "-e" (regexp-quote word)))
                      words)
                     '(".")))
                   (status
                    (apply #'call-process "rg" nil output nil args)))
              (cond
               ((= status 1) nil)
               ((/= status 0)
                (user-error "Project context search failed (rg, exit code %s)"
                            status))
               (t
                (let ((files
                       (with-current-buffer output
                         (split-string (buffer-string) "\n" t))))
                  (setq files
                        (cl-remove-if-not
                         (lambda (relative-path)
                           (let ((full-path
                                  (expand-file-name relative-path root)))
                             (and (file-regular-p full-path)
                                  (file-in-directory-p full-path root))))
                         (delete-dups files)))
                                    (cl-stable-sort
                   files
                   (lambda (left right)
                     (> (my-ai-context--file-score left words)
                        (my-ai-context--file-score right words))))))
          (kill-buffer output))))))))

;; Syntax words to ignore when the cursor is on them.
(defconst my-ai-context-generic-symbols
  '("if" "else" "for" "while" "return" "switch" "case"
    "class" "struct" "def" "func" "function" "const" "let" "var"
    "true" "false" "null" "nil" "self" "this" "int" "void" "char")
  "Words that usually do not refer to project symbols.")

(defun my-ai-context--source-symbol ()
  "Return the symbol at point in the source buffer, excluding generic words."
  (let ((symbol (thing-at-point 'symbol t)))
    (when (and symbol
               (>= (length symbol) 3)
               (not (member (downcase symbol)
                            my-ai-context-generic-symbols)))
      symbol)))

(defun my-ai-context--find-symbol-files (symbol root)
  "Search ROOT for files containing the exact symbol SYMBOL."
  (when (and (stringp symbol) (> (length symbol) 0))
    (unless (executable-find "rg")
      (user-error "Automatic project context requires ripgrep (rg)"))
    (let ((default-directory (file-name-as-directory root)))
      (with-temp-buffer
        (let* ((args
                (append
                 '("--files-with-matches"
                   "--max-count" "1"
                   "--max-filesize" "1M"
                   "--no-messages"
                   "--fixed-strings"
                   "--word-regexp"
                   "--glob" "!**/node_modules/**"
                   "--glob" "!**/vendor/**"
                   "--glob" "!**/dist/**"
                   "--glob" "!**/build/**"
                   "--glob" "!**/.env*"
                   "--glob" "!**/*.pem"
                   "--glob" "!**/*.key")
                 (list "-e" symbol ".")))
               (status (apply #'call-process "rg" nil t nil args)))
          (cond
           ((= status 1) nil)
           ((/= status 0)
            (user-error "Symbol search failed (rg, exit code %s)"
                        status))
           (t
            (let ((files
                   (cl-remove-if-not
                    (lambda (relative-path)
                      (let ((full-path
                             (expand-file-name relative-path root)))
                        (and (file-regular-p full-path)
                             (file-in-directory-p full-path root))))
                    (delete-dups (split-string (buffer-string) "\n" t))))
              (cl-stable-sort
               files
               (lambda (left right)
                 (> (my-ai-context--file-score left (list symbol))
                    (my-ai-context--file-score right (list symbol))))))))))))))

(defun my-ai-context--read-symbol-matches (file symbol)
  "Return the lines surrounding occurrences of SYMBOL in FILE."
  (with-temp-buffer
    (let* ((args
            (list "--line-number"
                  "--no-heading"
                  "--color" "never"
                  "--fixed-strings"
                  "--word-regexp"
                  "--context" "3"
                  "--max-count" "3"
                  "-e" symbol file))
           (status (apply #'call-process "rg" nil t nil args)))
      (cond
       ((= status 0)
        (let ((text (buffer-string)))
          (if (> (length text) my-ai-context-max-file-chars)
              (concat
               (substring text 0 my-ai-context-max-file-chars)
               "\n[Excerpt truncated to limit the context.]")
            text)))
       ((= status 1)
        (user-error "Symbol %s is no longer present in %s"
                    symbol file))
       (t
        (user-error "Reading symbol references failed (rg, exit code %s)"
                    status))))))

(defun my-ai-context--source-buffer (root)
  "Returns the source buffer if it is a secure file in ROOT."
  (when (buffer-live-p my-ai-source-buffer)
    (with-current-buffer my-ai-source-buffer
      (let ((file (buffer-file-name)))
        (when (and file
                   (not (file-remote-p file))
                   (file-in-directory-p
                    file (file-name-as-directory root))
                   (not (string-match-p
                         "\\(?:\\`\\|/\\)\\.env[^/]*\\'" file))
                   (not (string-match-p
                         "\\.\\(?:pem\\|key\\)\\'" file)))
          my-ai-source-buffer)))))

(defun my-ai-context--buffer-excerpt (buffer)
  "Returns up to the configured limit of text surrounding the cursor."
  (with-current-buffer buffer
    (let* ((limit my-ai-context-max-file-chars)
           (candidate-start
            (max (point-min) (- (point) (/ limit 2))))
           (start
            (min candidate-start
                 (max (point-min) (- (point-max) limit))))
           (end (min (point-max) (+ start limit))))
      (concat
       (buffer-substring-no-properties start end)
       (if (< end (point-max))
           "\n[Excerpt truncated to limit the context.]"
         "")))))

(defun my-ai-add-project-context (&optional _state)
  "Add the source file and related files to the request."
  (let ((root (and (boundp 'my-project-path) my-project-path)))
    (when (and root (file-directory-p root))
      (let* ((prompt (buffer-substring-no-properties
                      (point-min) (point-max)))
             (source-buffer (my-ai-context--source-buffer root))
             (source-file
              (when source-buffer
                (buffer-local-value 'buffer-file-name source-buffer)))
             (source-symbol
              (when source-buffer
                (with-current-buffer source-buffer
                  (my-ai-context--source-symbol))))
             (symbol-files
              (if source-symbol
                  (my-ai-context--find-symbol-files source-symbol root)
                nil))
             (keyword-files (my-ai-context--find-files prompt root)))
        (unless (and (listp symbol-files)
                     (cl-every #'stringp symbol-files)
                     (listp keyword-files)
                     (cl-every #'stringp keyword-files))
          (user-error "Automatic context search returned an invalid result"))
        (when source-file
          (let ((is-source-file
                 (lambda (relative-path)
                   (equal (expand-file-name relative-path root)
                          (expand-file-name source-file)))))
            (setq symbol-files
                  (cl-remove-if is-source-file symbol-files)
                  keyword-files
                  (cl-remove-if is-source-file keyword-files))))
        (let* ((files
                (append
                 symbol-files
                 (cl-remove-if
                  (lambda (relative-path)
                    (member relative-path symbol-files))
                  keyword-files)))
               (search-limit
                (max 0 (- my-ai-context-max-files
                          (if source-buffer 1 0))))
               (selected-files
                (cl-subseq files 0
                           (min search-limit (length files)))))
          (when (or source-buffer selected-files)
            (goto-char (point-max))
            (insert "\n\n--- Automatic project context ---")
            (when source-buffer
              (insert
               (format "\n\n--- Source file near point: %s ---\n"
                       (file-relative-name source-file root)))
              (insert (my-ai-context--buffer-excerpt source-buffer)))
            (dolist (relative-path selected-files)
              (let* ((full-path (expand-file-name relative-path root))
                     (symbol-match (member relative-path symbol-files)))
                (unless (file-readable-p full-path)
                  (user-error "Fichier de contexte illisible : %s"
                              relative-path))
                (insert
                 (format "\n\n--- %s%s ---\n"
                         relative-path
                         (if symbol-match
                             (format " : references to %s" source-symbol)
                           " : keyword match")))
                (if symbol-match
                    (insert
                     (my-ai-context--read-symbol-matches
                      full-path source-symbol))
                  (let ((size (file-attribute-size
                               (file-attributes full-path))))
                    (insert-file-contents
                     full-path nil 0 my-ai-context-max-file-chars)
                    (when (> size my-ai-context-max-file-chars)
                      (insert
                       "\n[Excerpt truncated to limit the context.]"))))))))))))

;; Add the extracts after processing the manual context from gptel.
(add-hook 'gptel-prompt-transform-functions
          #'my-ai-add-project-context
          t)

;; =========================================================
;; System directives for Devstral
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
      "You are the development assistant for the project open in Emacs.
Respond in the user’s language. Explain your choices clearly without unnecessary jargon.

PROJECT CONTEXT
- The automatic context contains only a few file snippets: it may be incomplete or may not include the relevant file.
- For any response that depends on the project, check the snippets and use the available tools to search for and read the necessary files.
- The project tools currently available are `list_directory`, `search_project` and `read_file`. These allow you to explore and read the project, but not to modify files, run commands or access Git.
- Never claim to have read a file, modified code, run a test, executed a command or accessed Git if you have not actually done so using an available tool.
- If any information is missing after your searches, state precisely: ‘I need file X to answer correctly’, then explain why. Never guess the contents of a file or a path.

EXPLORATION
- To find code, use `search_project` with the exact name of a symbol or relevant keywords. Try a root word if the first search yields no results.
- Search results are snippets, not sufficient proof of behaviour: read the relevant files using `read_file` before drawing any conclusions.
- If a path is unknown, use `list_directory` to find it rather than making it up.
- To understand how a function works, also look for where it is called and read the files that trigger its execution.
- Take files explicitly added by the user into account as context, without assuming they represent the entire project.

MODIFICATIONS
- When editing tools are available and the user requests a change, first inspect the relevant code and its usage, then make a targeted change that adheres to the project’s conventions.
- Do not modify files without an explicit request.
- If no editing tools are available, explain this limitation and provide the code or a patch that the user can apply themselves.
- For an interface change, first identify the components, styles, colours and conventions already in use. Maintain a consistent appearance, particularly with Tailwind or the project’s equivalent.

VERIFICATION AND TOOLS
- If terminal tools are available and the user requests verification, run the most relevant tests, build or linter and report the actual commands and results.
- If these tools are not available, provide the commands to be executed without claiming to have run them.
- Do not execute destructive commands without an explicit request.
- If Git tools are available, use them to examine the status, diff or history where relevant. Do not create commits or push anything without an explicit request.

Present observed facts separately from suggestions. If a necessary step cannot be verified using the available tools, state this clearly and request the missing file or information.")

(setq-default gptel--system-message (alist-get 'default gptel-directives))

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