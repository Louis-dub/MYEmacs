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
(global-set-key (kbd "C-c RET") #'gptel-send)
(global-set-key (kbd "C-c m") #'gptel-switch-model)
(global-set-key (kbd "C-c f") #'gptel-add-file)
(global-set-key (kbd "C-c r") #'gptel-context-remove-all)
(global-set-key (kbd "C-c d") #'my-cycle-gptel-directives)

(provide 'ai-gptel)
;;; ai-gptel.el ends here
