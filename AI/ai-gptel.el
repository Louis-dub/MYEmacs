;;; ai-gptel.el --- gptel and Ollama configuration -*- lexical-binding: t; -*-

(require 'use-package)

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

(defun my-ai--gptel-chat-buffer ()
  "Return the current, visible, or most recently used gptel buffer."
  (or (and (bound-and-true-p gptel-mode)
           (current-buffer))
      (catch 'chat-buffer
        (dolist (window (window-list))
          (let ((buffer (window-buffer window)))
            (when (with-current-buffer buffer
                    (bound-and-true-p gptel-mode))
              (throw 'chat-buffer buffer)))))
      (catch 'chat-buffer
        (dolist (buffer (buffer-list))
          (when (with-current-buffer buffer
                  (bound-and-true-p gptel-mode))
            (throw 'chat-buffer buffer))))))

(defun my-ai-debug ()
  "Prepare a debug request from the current project file."
  (interactive)
  (require 'ai-directives)
  (let* ((root (and (boundp 'my-project-path) my-project-path))
         (source-file (buffer-file-name))
         (source-buffer (current-buffer)))
    (unless (and (not (bound-and-true-p gptel-mode))
                 root
                 (file-directory-p root)
                 source-file
                 (not (file-remote-p source-file))
                 (file-in-directory-p
                  source-file (file-name-as-directory root)))
      (user-error "Run debug from a file inside the open project"))
    (let* ((raw-symptom (read-string "Bug symptom or error: "))
           (symptom (my-ai-debug--limit-symptom raw-symptom)))
      (when (string-match-p "\\`[[:space:]]*\\'" symptom)
        (user-error "A bug symptom or error message is required"))
      (when (> (length raw-symptom) my-ai-debug-symptom-max-chars)
        (message "Debug symptom shortened to %s characters"
                 my-ai-debug-symptom-max-chars))
      (unless (alist-get 'debug gptel-directives)
        (user-error "The gptel debug directive is not configured"))
      (setq my-ai-source-buffer source-buffer)
      (my-ai-open-chat)
      (let ((chat-buffer (my-ai--gptel-chat-buffer)))
        (unless chat-buffer
          (user-error "gptel did not open a chat buffer"))
        (with-current-buffer chat-buffer
          (setq-local gptel-model 'devstral)
          (setq my-current-directive-key 'debug)
          (setq-local gptel--system-message
                      (alist-get 'debug gptel-directives))
          (goto-char (point-max))
          (unless (bolp)
            (insert "\n\n"))
          (insert "Debug this project issue using the automatic project context:\n\n"
                  symptom)
          (gptel-send))))))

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
