;;; ai-project-tools.el --- Project and Git tools for gptel -*- lexical-binding: t; -*-

(require 'gptel)

(defvar my-project-path nil
  "Root directory of the project currently open in Emacs.")

(defun my-require-project ()
  "Return the open project root or report that none is open."
  (if (null my-project-path)
      (user-error "No project is open")
    my-project-path))

(defun my-project-full-path (path)
  "Return PATH expanded under the project root."
  (let ((file (expand-file-name path (my-require-project))))
    (unless (file-in-directory-p file my-project-path)
      (user-error "File is outside the project"))
    file))

(defconst my-ai-project-tool-max-output-chars 2500
  "Maximum number of characters returned by a project inspection tool.")

(defun my-ai-project-tool--limit-output (text)
  "Limit TEXT to the configured tool-output budget, retaining its beginning and end."
  (let* ((marker "\n[Middle of output omitted to preserve debug context.]\n")
         (retained (/ (- my-ai-project-tool-max-output-chars
                         (length marker))
                      2)))
    (if (<= (length text) my-ai-project-tool-max-output-chars)
        text
      (concat (substring text 0 retained)
              marker
              (substring text (- (length text) retained))))))

(defun my-tool-list-directory (path)
  "Return the files and subdirectories of project-relative PATH."
  (let ((full-path (my-project-full-path path)))
    (my-ai-project-tool--limit-output
     (mapconcat (lambda (file)
                  (if (file-directory-p file)
                      (concat (file-name-nondirectory file) "/")
                    (file-name-nondirectory file)))
                (directory-files full-path t directory-files-no-dot-files-regexp)
                "\n"))))

(gptel-make-tool
 :name "list_directory"
 :function #'my-tool-list-directory
 :description "Lists the files and subfolders of a folder in the project. Folders end with a slash."
 :args '((:name "path"
                :type string
                :description "Path of the folder, relative to the project root. Use \".\" for the root itself."))
 :category "Project")

(defun my-tool-read-file (path)
  "Return the contents of project-relative file PATH."
  (let ((full-path (my-project-full-path path)))
    (with-temp-buffer
      (insert-file-contents full-path)
      (my-ai-project-tool--limit-output (buffer-string)))))

(gptel-make-tool
 :name "read_file"
 :function #'my-tool-read-file
 :description "Reads a project file, returning its beginning and end if it exceeds the output limit. Use search_project first to find exact line numbers, then use read_file_range for the relevant code. If content is truncated, search for narrower symbols instead of assuming omitted content."
 :args '((:name "path"
                :type string
                :description "Path of the file, relative to the project root, for example \"src/main.c\"."))
 :category "Project")

(defun my-tool-read-file-range (path start-line end-line)
  "Return numbered lines START-LINE through END-LINE from project file PATH."
  (unless (and (integerp start-line)
               (integerp end-line)
               (> start-line 0)
               (>= end-line start-line)
               (<= (- end-line start-line) 119))
    (user-error "Line range must be positive and no longer than 120 lines"))
  (let ((full-path (my-project-full-path path)))
    (unless (file-readable-p full-path)
      (user-error "Project file is not readable: %s" path))
    (with-temp-buffer
      (insert-file-contents full-path)
      (goto-char (point-min))
      (unless (= (forward-line (1- start-line)) 0)
        (user-error "Start line %d is outside %s" start-line path))
      (let ((line-number start-line)
            lines)
        (while (and (<= line-number end-line) (not (eobp)))
          (push (format "%d:%s"
                        line-number
                        (buffer-substring-no-properties
                         (line-beginning-position)
                         (line-end-position)))
                lines)
          (forward-line 1)
          (setq line-number (1+ line-number)))
        (my-ai-project-tool--limit-output
         (format "%s:%d-%d\n%s"
                 path start-line end-line
                 (mapconcat #'identity (nreverse lines) "\n")))))))

(gptel-make-tool
 :name "read_file_range"
 :function #'my-tool-read-file-range
 :description "Reads a bounded, line-numbered range from a project file. Use search_project results to select a complete relevant function or caller range. For a root-cause claim, read and connect the caller, callee, and relevant state/data changes; an isolated function is not enough."
 :args '((:name "path"
                :type string
                :description "Path relative to the project root.")
         (:name "start_line"
                :type integer
                :description "First line to return, starting at 1.")
         (:name "end_line"
                :type integer
                :description "Last line to return; the range may contain at most 120 lines."))
 :category "Project")

(defun my-tool-search-project (pattern)
  "Search the project for regular expression PATTERN."
  (let ((default-directory (my-require-project)))
    (my-ai-project-tool--limit-output
     (mapconcat #'identity
                (process-lines-ignore-status
                 "rg" "--line-number" "--no-heading"
                 "--max-count" "10"
                 "--max-columns" "500"
                 "--max-columns-preview"
                 "--max-filesize" "1M"
                 "-e" pattern ".")
                "\n"))))

(gptel-make-tool
 :name "search_project"
 :function #'my-tool-search-project
 :description "Searches the project for a regular expression and returns matching lines formatted as file:line:text, bounded to preserve context. For cross-file debugging, search definitions and every relevant call site, then read the connected caller/callee/state-transition ranges and reconstruct one execution path before concluding. Use exact symbols first, then short word stems where useful (for example \"rotat\" matches \"rotate\" and \"rotation\")."
 :args '((:name "pattern"
                :type string
                :description "A regular expression to search for in file contents."))
 :category "Project")

(defconst my-ai-command-allowed-programs
  '("make" "cmake" "ctest" "ninja"
    "npm" "pnpm" "yarn" "bun"
    "python" "python3" "pytest" "uv" "poetry" "tox"
    "cargo" "go" "dotnet" "mvn" "gradle" "mix"
    "bundle" "rake" "composer" "php"
    "ruff" "mypy" "flake8" "eslint" "prettier"
    "swift" "xcodebuild")
  "Executables permitted by the project command tool.")

(defconst my-ai-command-timeout-seconds 120
  "Maximum time allowed for a project command.")

(defconst my-ai-command-max-output-chars 20000
  "Maximum command output retained while a project command is running.")

(defvar my-ai-command-run-counter 0
  "Counter used to generate unique project command process names.")

(defvar my-ai-command-preconfirmed-command nil
  "Project command already confirmed by an enclosing Emacs workflow.")

(defun my-tool-run-project-command (command)
  "Run a confirmed project COMMAND and return its output and exit status."
  (let* ((root (file-name-as-directory
                (expand-file-name (my-require-project))))
         (arguments
          (condition-case err
              (split-string-and-unquote command)
            (error
             (user-error "Invalid command syntax: %s"
                         (error-message-string err))))))
    (when (file-remote-p root)
      (user-error "Project commands cannot run in remote directories"))
    (unless (file-directory-p root)
      (user-error "The open project directory does not exist: %s" root))
    (when (or (not (stringp command))
              (string-empty-p command)
              (> (length command) 2000))
      (user-error "Command must contain between 1 and 2000 characters"))
    (when (string-match-p "[\n\r;&|<>`$]" command)
      (user-error "Use one command without shell operators"))
    (unless arguments
      (user-error "No command was provided"))
    (let* ((program (car arguments))
           (executable
            (progn
              (unless (member program my-ai-command-allowed-programs)
                (user-error "Executable is not allowed: %s" program))
              (or (executable-find program)
                  (user-error "Executable not found: %s" program)))))
      (unless (or (equal command my-ai-command-preconfirmed-command)
                  (yes-or-no-p
                   (format "Run this command?\n\n%s\n\nDirectory: %s "
                           command root)))
        (user-error "Project command cancelled"))
      (let ((output-buffer (generate-new-buffer " *my-ai-command-output*"))
            (output-truncated nil)
            process)
        (unwind-protect
            (let ((default-directory root))
              (setq my-ai-command-run-counter
                    (1+ my-ai-command-run-counter))
              (setq process
                    (make-process
                     :name (format "my-ai-project-command-%d"
                                   my-ai-command-run-counter)
                     :buffer nil
                     :command (cons executable (cdr arguments))
                     :connection-type 'pipe
                     :noquery t
                     :filter
                     (lambda (_process chunk)
                       (let ((remaining
                              (- my-ai-command-max-output-chars
                                 (with-current-buffer output-buffer
                                   (buffer-size)))))
                         (when (> (length chunk) remaining)
                           (setq output-truncated t))
                         (when (> remaining 0)
                           (with-current-buffer output-buffer
                             (insert
                              (substring chunk 0
                                         (min remaining
                                              (length chunk))))))))))
              (let ((deadline (+ (float-time)
                                 my-ai-command-timeout-seconds)))
                (while (process-live-p process)
                  (accept-process-output process 0.1)
                  (when (> (float-time) deadline)
                    (delete-process process)
                    (user-error "Command timed out after %s seconds: %s"
                                my-ai-command-timeout-seconds command))))
              (let ((output
                     (with-current-buffer output-buffer
                       (buffer-string))))
                (my-ai-project-tool--limit-output
                 (format "Command: %s\nDirectory: %s\nExit code: %d\n%s%s"
                         command
                         root
                         (process-exit-status process)
                         (if (string-empty-p output) "[No output]" output)
                         (if output-truncated
                             "\n[Output truncated at the configured limit.]"
                           "")))))
          (when (and process (process-live-p process))
            (delete-process process))
          (when (buffer-live-p output-buffer)
            (kill-buffer output-buffer)))))))

(gptel-make-tool
 :name "run_project_command"
 :function #'my-tool-run-project-command
 :description "Runs one project test, build, or lint command. First inspect the project's README and build or package files to find a relevant command. The user must confirm the exact command and project directory in Emacs before it runs. Use one command only; shell operators are rejected. The result includes the exit code and captured output."
 :args '((:name "command"
                :type string
                :description "A single project test, build, or lint command, for example \"make test\" or \"npm run lint\"."))
 :category "Project")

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
              (my-ai-project-tool--limit-output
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

(defun my-ai-project--writable-file-path (path &optional must-exist)
  "Validate project-relative PATH and return its absolute path.
When MUST-EXIST is non-nil, PATH must name a writable regular file.
Otherwise, PATH must not already exist and its parent directory must exist."
  (unless (and (stringp path)
               (not (string-empty-p path))
               (not (file-name-absolute-p path)))
    (user-error "File path must be a non-empty project-relative path"))
  (let* ((project (my-require-project))
         (_ (when (file-remote-p project)
              (user-error "Project file editing is not supported remotely")))
         (root (file-name-as-directory (file-truename project)))
         (file (expand-file-name path root))
         (parent (file-name-directory file)))
    (unless (file-directory-p parent)
      (user-error "Parent directory does not exist: %s" parent))
    (let ((real-parent (file-name-as-directory (file-truename parent))))
      (unless (string-prefix-p root real-parent)
        (user-error "File is outside the project")))
    (when (file-symlink-p file)
      (user-error "Editing symbolic links is not supported: %s" path))
    (if must-exist
        (unless (and (file-regular-p file)
                     (file-writable-p file))
          (user-error "Project file is not a writable regular file: %s" path))
      (when (file-exists-p file)
        (user-error "File already exists: %s" path))
      (unless (file-writable-p parent)
        (user-error "Parent directory is not writable: %s" parent)))
    file))

(defun my-ai-project--confirm-write (operation path)
  "Ask the user to confirm OPERATION on project-relative PATH."
  (unless (yes-or-no-p
           (format "Allow AI to %s?\n\nFile: %s\n\nProject: %s "
                   operation path (my-require-project)))
    (user-error "Project file modification cancelled")))

(defun my-ai-project--write-buffer (file &optional must-be-new)
  "Write the current buffer contents to FILE.
When MUST-BE-NEW is non-nil, refuse to overwrite an existing file."
  (write-region (point-min) (point-max) file nil 'silent nil must-be-new))

(defun my-tool-append-function (function-name function-code file-path)
  "Append FUNCTION-CODE, named FUNCTION-NAME, to project file FILE-PATH."
  (unless (and (stringp function-name)
               (not (string-empty-p function-name))
               (not (string-match-p "[\n\r]" function-name))
               (stringp function-code)
               (not (string-empty-p function-code)))
    (user-error "Function name and code must be non-empty; name must be one line"))
  (let ((file (my-ai-project--writable-file-path file-path t)))
    (my-ai-project--confirm-write "append a function to the project file" file-path)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-max))
      (unless (= (point) (point-min))
        (unless (bolp)
          (insert "\n"))
        (insert "\n"))
      (insert function-code)
      (unless (bolp)
        (insert "\n"))
      (my-ai-project--write-buffer file))
    (format "Appended function %s to %s" function-name file-path)))

(gptel-make-tool
 :name "append_function_to_file"
 :function #'my-tool-append-function
 :description "Appends a named function to an existing project file. Inspect the file first; use this only when appending at the end is appropriate. The user must confirm the write in Emacs."
 :args '((:name "function_name"
                :type string
                :description "A one-line name or label for the function.")
         (:name "function_code"
                :type string
                :description "The complete function definition to append.")
         (:name "file_path"
                :type string
                :description "Existing project-relative file path."))
 :category "Project")

(defun my-tool-add-documentation (file-path documentation)
  "Insert DOCUMENTATION at the beginning of project file FILE-PATH."
  (unless (and (stringp documentation)
               (not (string-empty-p documentation)))
    (user-error "Documentation must not be empty"))
  (let ((file (my-ai-project--writable-file-path file-path t)))
    (my-ai-project--confirm-write "insert documentation at the beginning of the project file"
                                  file-path)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (insert documentation "\n\n")
      (my-ai-project--write-buffer file))
    (format "Inserted documentation at the beginning of %s" file-path)))

(gptel-make-tool
 :name "add_documentation_to_file"
 :function #'my-tool-add-documentation
 :description "Inserts documentation at the beginning of an existing project file. Inspect the file first and use this only when a file-level preamble is appropriate. The user must confirm the write in Emacs."
 :args '((:name "file_path"
                :type string
                :description "Existing project-relative file path.")
         (:name "documentation"
                :type string
                :description "Documentation text to insert at the start of the file."))
 :category "Project")

(defun my-tool-replace-file-text (file-path old-text new-text)
  "Replace the unique occurrence of OLD-TEXT with NEW-TEXT in FILE-PATH."
  (unless (and (stringp old-text)
               (not (string-empty-p old-text))
               (stringp new-text))
    (user-error "Old text must be non-empty and new text must be a string"))
  (let ((file (my-ai-project--writable-file-path file-path t))
        matches match-start)
    (my-ai-project--confirm-write "replace text in the project file" file-path)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (while (search-forward old-text nil t)
        (setq matches (1+ (or matches 0))
              match-start (match-beginning 0))
        (goto-char (1+ match-start)))
      (unless (eq matches 1)
        (user-error "Expected exactly one occurrence of old text in %s; found %s"
                    file-path (or matches 0)))
      (goto-char match-start)
      (delete-region match-start (+ match-start (length old-text)))
      (insert new-text)
      (my-ai-project--write-buffer file))
    (format "Replaced the unique matching text in %s" file-path)))

(gptel-make-tool
 :name "replace_file_text"
 :function #'my-tool-replace-file-text
 :description "Replaces one exact, unique text block in an existing project file. Read the file first and include enough surrounding text to identify the intended block. The operation fails unless the old text occurs exactly once; the user must confirm the write in Emacs."
 :args '((:name "file_path"
                :type string
                :description "Existing project-relative file path.")
         (:name "old_text"
                :type string
                :description "Exact existing text to replace; it must occur exactly once.")
         (:name "new_text"
                :type string
                :description "Replacement text. An empty string deletes the matched text."))
 :category "Project")

(defun my-tool-create-file (file-path content)
  "Create project-relative file FILE-PATH with CONTENT."
  (unless (stringp content)
    (user-error "File content must be a string"))
  (let ((file (my-ai-project--writable-file-path file-path)))
    (my-ai-project--confirm-write "create a project file" file-path)
    (with-temp-buffer
      (insert content)
      (my-ai-project--write-buffer file 'excl))
    (format "Created project file %s" file-path)))

(gptel-make-tool
 :name "create_project_file"
 :function #'my-tool-create-file
 :description "Creates a new file inside the open project. It refuses to overwrite an existing file and requires the parent directory to exist. The user must confirm the write in Emacs."
 :args '((:name "file_path"
                :type string
                :description "New project-relative file path.")
         (:name "content"
                :type string
                :description "Complete contents for the new file."))
 :category "Project")

(setq gptel-tools
      (list (gptel-get-tool "list_directory")
            (gptel-get-tool "read_file")
            (gptel-get-tool "read_file_range")
            (gptel-get-tool "search_project")
            (gptel-get-tool "replace_file_text")
            (gptel-get-tool "append_function_to_file")
            (gptel-get-tool "add_documentation_to_file")
            (gptel-get-tool "create_project_file")
            (gptel-get-tool "git_project_info")
            (gptel-get-tool "run_project_command")))

(provide 'ai-project-tools)
;;; ai-project-tools.el ends here
