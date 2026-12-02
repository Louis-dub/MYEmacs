;;; config-ia.el --- AI configuration entry point -*- lexical-binding: t; -*-

(let ((ai-config-directory
       (expand-file-name
        "AI"
        (file-name-directory (or load-file-name user-init-file)))))
  (add-to-list 'load-path ai-config-directory))

(require 'ai-gptel)
(require 'ai-project-tools)
(require 'ai-context)
(require 'ai-directives)

(provide 'config-ia)
;;; config-ia.el ends here
