;;; ai-context.el --- Automatic project context for gptel -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'gptel)

(defconst my-ai-context-max-files 3
  "Maximum number of files added automatically.")

(defconst my-ai-context-max-file-chars 4500
  "Maximum number of characters read from each file.")

(defconst my-ai-debug-context-max-chars 4300
  "Maximum number of automatic context characters added to a debug request.")

(defconst my-ai-debug-request-max-chars 6000
  "Maximum number of user-prompt and automatic-context characters for debug.")

(defconst my-ai-debug-max-files 3
  "Maximum number of project files included in a debug request.")

(defconst my-ai-debug-file-max-chars 1500
  "Maximum number of characters read from each file in a debug request.")

(defvar-local my-ai-debug-context-added nil
  "Non-nil after automatic context has been added to this debug chat.")

(defconst my-ai-context-stop-words
  '("alors" "avec" "aussi" "dans" "depuis" "est-ce" "faire" "fait"
    "mais" "même" "pour" "pourquoi" "quand" "quelle" "quelles"
    "quels" "comment" "this" "that" "what" "when" "where" "which"
    "with" "from" "does" "have" "show" "tell" "explain" "please"
    "about" "code" "file" "fichier" "fonction" "function"
    "error" "errors" "failed" "failure" "crash" "crashed" "core"
    "dumped" "signal" "instruction" "double" "free" "corruption"
    "exception" "runtime" "unexpected" "behavior" "behaviour")
  "Common words that are not useful for locating files.")

(defun my-ai-context--limit-text (text limit marker)
  "Return TEXT shortened to LIMIT characters, using MARKER if necessary."
  (cond
   ((<= limit 0) "")
   ((<= (length text) limit) text)
   ((<= limit (length marker))
    (substring marker 0 limit))
   (t
    (concat (substring text 0 (- limit (length marker)))
            marker))))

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
  "Count how many instances of words in WORDS appear in PATH."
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
                        (my-ai-context--file-score right words))))))))
          (kill-buffer output))))))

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
                    (delete-dups (split-string (buffer-string) "\n" t)))))
              (cl-stable-sort
               files
               (lambda (left right)
                 (> (my-ai-context--file-score left (list symbol))
                    (my-ai-context--file-score right (list symbol)))))))))))))

(defun my-ai-context--read-symbol-matches (file symbol &optional max-chars)
  "Return the lines surrounding occurrences of SYMBOL in FILE."
  (with-temp-buffer
    (let* ((limit (or max-chars my-ai-context-max-file-chars))
           (args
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
        (my-ai-context--limit-text
         (buffer-string) limit
         "\n[Excerpt shortened to the character limit.]"))
       ((= status 1)
        (user-error "Symbol %s is no longer present in %s"
                    symbol file))
       (t
        (user-error "Reading symbol references failed (rg, exit code %s)"
                    status))))))

(defun my-ai-context--read-keyword-matches (file words max-chars)
  "Return numbered excerpts around WORDS in FILE, limited to MAX-CHARS."
  (with-temp-buffer
    (let* ((args
            (append
             '("--line-number"
               "--no-heading"
               "--color" "never"
               "--fixed-strings"
               "--max-columns" "500"
               "--max-columns-preview"
               "--context" "2"
               "--max-count" "2")
             (cl-mapcan
              (lambda (word)
                (list "-e" word))
              words)
             (list file)))
           (status (apply #'call-process "rg" nil t nil args)))
      (cond
       ((= status 0)
        (my-ai-context--limit-text
         (buffer-string) max-chars
         "\n[Excerpt shortened to the character limit.]"))
       ((= status 1)
        (user-error "Keyword matches are no longer present in %s" file))
       (t
        (user-error "Reading keyword matches failed (rg, exit code %s)"
                    status))))))

(defun my-ai-context--source-buffer (root)
  "Return the source buffer if it is a safe file inside ROOT."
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

(defun my-ai-context--buffer-excerpt (buffer &optional max-chars)
  "Return up to the configured character limit around point in BUFFER."
  (with-current-buffer buffer
    (let* ((limit (or max-chars my-ai-context-max-file-chars))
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

(defun my-ai-context--project-overview (root)
  "Return a bounded inventory and build configuration summary for ROOT."
  (let* ((entries
          (cl-remove-if
           (lambda (entry)
             (or (string-prefix-p "." entry)
                 (string-match-p
                  "\\.\\(?:pem\\|key\\)\\'" entry)))
           (directory-files root nil directory-files-no-dot-files-regexp)))
         (entry-text
          (mapconcat
           (lambda (entry)
             (if (file-directory-p (expand-file-name entry root))
                 (concat entry "/")
               entry))
           (cl-subseq entries 0 (min 60 (length entries)))
           "\n"))
         (config-files
          '("GNUmakefile" "makefile" "Makefile" "CMakeLists.txt"
            "pyproject.toml" "pytest.ini" "setup.cfg" "requirements.txt"
            "package.json" "tsconfig.json"))
         (config-sections
          (delq
           nil
           (mapcar
            (lambda (name)
              (let ((path (expand-file-name name root)))
                (when (and (file-readable-p path)
                           (file-in-directory-p
                            path (file-name-as-directory root))
                           (<= (file-attribute-size (file-attributes path))
                               100000))
                  (with-temp-buffer
                    (insert-file-contents path)
                    (format "\n--- %s ---\n%s"
                            name
                            (my-ai-context--limit-text
                             (buffer-string) 700
                             "\n[Build configuration excerpt truncated.]"))))))
            config-files))))
    (my-ai-context--limit-text
     (format "\n\n--- Project overview ---\nTop-level project entries:\n%s%s"
             entry-text
             (mapconcat #'identity config-sections ""))
     2500
     "\n[Project overview shortened to preserve debug context.]")))

(defun my-ai-add-project-context--build (&optional _state)
  "Add the source file and related files to the request."
  (let* ((root (and (boundp 'my-project-path) my-project-path))
         (debug-request
          (eq (and (boundp 'my-current-directive-key)
                   my-current-directive-key)
              'debug)))
    (when (and root (file-directory-p root))
      (let* ((prompt (buffer-substring-no-properties
                      (point-min) (point-max)))
             (prompt-length (length prompt)))
        (when (and debug-request
                   (> prompt-length (- my-ai-debug-request-max-chars 500)))
          (user-error
           "Debug prompt leaves too little room for automatic project context"))
        (let* ((context-budget
                (if debug-request
                    (min my-ai-debug-context-max-chars
                         (- my-ai-debug-request-max-chars prompt-length))
                  nil))
               (max-files
                (if debug-request
                    my-ai-debug-max-files
                  my-ai-context-max-files))
               (max-file-chars
                (if debug-request
                    my-ai-debug-file-max-chars
                  my-ai-context-max-file-chars))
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
               (keyword-words
                (if debug-request
                    (my-ai-context--keywords prompt)
                  nil))
               (keyword-files
                (unless debug-request
                  (my-ai-context--find-files prompt root))))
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
                  (max 0 (- max-files
                            (if source-buffer 1 0))))
                 (selected-files
                  (cl-subseq files 0
                             (min search-limit (length files))))
                 (context-start (point-max)))
            (when (or debug-request source-buffer selected-files)
              (goto-char (point-max))
              (insert (if debug-request
                          "\n\n--- Automatic debug project context ---"
                        "\n\n--- Automatic project context ---"))
              (when source-buffer
                (insert
                 (format "\n\n--- Source file near line %s: %s ---\n"
                         (with-current-buffer source-buffer
                           (line-number-at-pos))
                         (file-relative-name source-file root)))
                (insert
                 (my-ai-context--buffer-excerpt
                  source-buffer max-file-chars)))
              (when debug-request
                (insert (my-ai-context--project-overview root)))
              (dolist (relative-path selected-files)
                (let* ((full-path (expand-file-name relative-path root))
                       (symbol-match (member relative-path symbol-files)))
                  (unless (file-readable-p full-path)
                    (user-error "Unreadable context file: %s"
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
                        full-path source-symbol max-file-chars))
                    (if debug-request
                        (insert
                         (my-ai-context--read-keyword-matches
                          full-path keyword-words max-file-chars))
                      (let ((size (file-attribute-size
                                   (file-attributes full-path))))
                        (insert-file-contents
                         full-path nil 0 max-file-chars)
                        (when (> size max-file-chars)
                          (insert
                           "\n[Excerpt truncated to limit the context.]")))))))
              (when debug-request
                (let* ((context
                        (buffer-substring-no-properties
                         context-start (point-max)))
                       (limited-context
                        (my-ai-context--limit-text
                         context context-budget
                         "\n[Automatic context shortened to fit the character budget.]")))
                  (unless (equal context limited-context)
                    (delete-region context-start (point-max))
                    (goto-char context-start)
                    (insert limited-context)))))))))))

(defun my-ai-add-project-context (&optional state)
  "Add automatic context once per debug chat; preserve later investigation turns."
  (let* ((debug-request
          (eq (and (boundp 'my-current-directive-key)
                   my-current-directive-key)
              'debug))
         (source-context-added
          (and debug-request
               (buffer-live-p my-ai-source-buffer)
               (buffer-local-value 'my-ai-debug-context-added
                                   my-ai-source-buffer)))
         (context-already-present
          (and debug-request
               (save-excursion
                 (goto-char (point-min))
                 (search-forward "--- Automatic debug project context ---"
                                 nil t))))
         (prompt-too-long
          (and debug-request
               (> (buffer-size)
                  (- my-ai-debug-request-max-chars 500)))))
    (unless (or (not debug-request)
                my-ai-debug-context-added
                source-context-added
                context-already-present
                prompt-too-long)
      (my-ai-add-project-context--build state)
      (setq-local my-ai-debug-context-added t)
      (when (buffer-live-p my-ai-source-buffer)
        (with-current-buffer my-ai-source-buffer
          (setq-local my-ai-debug-context-added t))))
    (when (and prompt-too-long
               (not (or my-ai-debug-context-added
                        source-context-added
                        context-already-present)))
      (message "Automatic debug context skipped: existing prompt exceeds its character budget"))))

(add-hook 'gptel-prompt-transform-functions
          #'my-ai-add-project-context
          t)

(provide 'ai-context)
;;; ai-context.el ends here
