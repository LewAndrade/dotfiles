;;; my-zmk-keymap.el --- Visual ZMK keymap editor for Sofle -*- lexical-binding: t; -*-

;;; Commentary:
;; Visual, Evil-first ZMK keymap editor for Doom Emacs tailored to a 60-key
;; split Sofle keyboard with two rotary encoders.
;;
;; In graphical Emacs with SVG support, renders a staggered split Sofle vector
;; layout styled with the active Everforest (Light/Dark) palette.  To keep
;; movement (`h/j/k/l') instant on Retina displays, the board is composed from
;; cached column/header/encoder SVG strips and updated in place without
;; re-rasterizing unchanged columns or erasing the buffer.
;;
;; Parses and surgically rewrites `bindings' and `sensor-bindings' inside a
;; Devicetree `.keymap' file without disturbing `#include', `#define',
;; `conditional_layers', `macros', or comments.

;;; Code:

(require 'cl-lib)
(require 'compile)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'transient)

(declare-function evil-define-key* "evil-core")
(declare-function evil-normalize-keymaps "evil-core")
(declare-function evil-set-initial-state "evil-core")
(declare-function evil-snipe-local-mode "evil-snipe")
(declare-function evil-snipe-override-local-mode "evil-snipe")
(declare-function magit-status "magit-status")
(defvar evil-snipe-disabled-modes)

;;; Customization

(defgroup my-zmk-keymap nil
  "Visual ZMK keymap editor and local builder."
  :group 'tools
  :prefix "my/zmk-keymap-")

(defcustom my/zmk-keymap-repo-dir (expand-file-name "~/Dev/zmk-config")
  "Root directory of the local `zmk-config' repository."
  :type 'directory)

(defcustom my/zmk-keymap-file "config/sofle.keymap"
  "Relative path (from `my/zmk-keymap-repo-dir') to the keymap file."
  :type 'string)

(defcustom my/zmk-keymap-build-script "scripts/zmk-build.sh"
  "Relative path (from `my/zmk-keymap-repo-dir') to the local build script."
  :type 'string)

(defcustom my/zmk-keymap-use-svg t
  "When non-nil, render the vector SVG keyboard in graphical Emacs."
  :type 'boolean)

;;; Faces (used by text fallback and header/messages)

(defface my/zmk-keymap-border
  '((t :inherit shadow))
  "Default border face for text keycaps.")

(defface my/zmk-keymap-selected-border
  '((t :inherit font-lock-keyword-face :weight bold))
  "Border face for the currently selected text keycap.")

(defface my/zmk-keymap-selected-body
  '((t :inherit region :weight bold))
  "Interior face for the currently selected text keycap.")

(defface my/zmk-keymap-swap-border
  '((t :inherit warning :weight bold))
  "Border face for the keycap marked as swap source.")

(defface my/zmk-keymap-kp
  '((t :inherit default :weight semibold))
  "Face for normal `&kp' keys.")

(defface my/zmk-keymap-modtap
  '((t :inherit font-lock-function-name-face :weight semibold))
  "Face for mod-tap / modifier-wrapped keys.")

(defface my/zmk-keymap-layer
  '((t :inherit font-lock-keyword-face :weight bold))
  "Face for layer-switching bindings (`&mo', `&lt', `&to', `&tog', `&sl').")

(defface my/zmk-keymap-special
  '((t :inherit font-lock-constant-face :weight semibold))
  "Face for Bluetooth, RGB, power, and bootloader bindings.")

(defface my/zmk-keymap-macro
  '((t :inherit font-lock-type-face :weight semibold))
  "Face for custom macros and user behaviors.")

(defface my/zmk-keymap-trans
  '((t :inherit shadow))
  "Face for `&trans' bindings.")

(defface my/zmk-keymap-none
  '((t :inherit font-lock-comment-face))
  "Face for `&none' bindings.")

(defface my/zmk-keymap-sublabel
  '((t :inherit font-lock-comment-face))
  "Face for the secondary line on a text keycap (same pitch to preserve grid).")

(defface my/zmk-keymap-tab-active
  '((t :inherit mode-line-emphasis :inverse-video t :weight bold))
  "Face for the active layer tab in text mode.")

(defface my/zmk-keymap-tab-inactive
  '((t :inherit shadow))
  "Face for inactive layer tabs in text mode.")

;;; Sofle Physical Geometry (60 keys + 2 rotary encoders)

(defconst my/zmk-keymap-sofle-grid
  '([0   1   2   3   4   5   nil nil 6   7   8   9   10  11]
    [12  13  14  15  16  17  nil nil 18  19  20  21  22  23]
    [24  25  26  27  28  29  nil nil 30  31  32  33  34  35]
    [36  37  38  39  40  41  42  43  44  45  46  47  48  49]
    [nil nil 50  51  52  53  54  55  56  57  58  59  nil nil])
  "Sofle 60-key physical matrix mapped onto a 5x14 logical grid.")

(defconst my/zmk-keymap-cell-inner 7
  "Inner character width of a text fallback keycap.")

;; Logical SVG geometry units (scaled by exact integer-derived scale factor).
(defconst my/zmk-svg-col-stagger
  [16 12 4 -4 2 10 18   18 10 2 -4 4 12 16]
  "Per-column vertical stagger in logical SVG units matching a Sofle.")

(defconst my/zmk-svg-col-w 66)
(defconst my/zmk-svg-cap-outer-w 12)
(defconst my/zmk-svg-cap-inner-w 6)
(defconst my/zmk-svg-split-gap-w 72)
;; Half width = 12 + 7*66 + 6 = 480; total board width = 480 + 72 + 480 = 1032.
(defconst my/zmk-svg-half-w 480)
(defconst my/zmk-svg-board-w 1032)
(defconst my/zmk-svg-header-h 56)
(defconst my/zmk-svg-plate-h 376)
(defconst my/zmk-svg-enc-h 58)
(defconst my/zmk-svg-insp-h 66)

;;; ZMK Keycode and Behavior Catalog

(defconst my/zmk-keymap-behaviors
  '(("&kp"         . ("Key press"              1 key))
    ("&mt"         . ("Mod-tap (hold, tap)"    2 mod key))
    ("&mo"         . ("Momentary layer"        1 layer))
    ("&lt"         . ("Layer-tap (layer, tap)" 2 layer key))
    ("&to"         . ("Switch to layer"        1 layer))
    ("&tog"        . ("Toggle layer"           1 layer))
    ("&sl"         . ("Sticky layer"           1 layer))
    ("&sk"         . ("Sticky key"             1 key))
    ("&kt"         . ("Key toggle"             1 key))
    ("&bt"         . ("Bluetooth control"      1 bt))
    ("&out"        . ("Output USB/BLE"         1 out))
    ("&rgb_ug"     . ("RGB underglow"          1 rgb))
    ("&ext_power"  . ("External power"         1 ext-power))
    ("&bootloader" . ("Enter UF2 bootloader"   0))
    ("&sys_reset"  . ("System reset"           0))
    ("&trans"      . ("Transparent (fallthru)" 0))
    ("&none"       . ("None (disabled)"        0)))
  "Built-in ZMK behaviors mapped to (DESCRIPTION ARITY . ARG-TYPES).")

(defconst my/zmk-keymap-keycodes
  '(;; Letters
    ("A" . "A") ("B" . "B") ("C" . "C") ("D" . "D") ("E" . "E")
    ("F" . "F") ("G" . "G") ("H" . "H") ("I" . "I") ("J" . "J")
    ("K" . "K") ("L" . "L") ("M" . "M") ("N" . "N") ("O" . "O")
    ("P" . "P") ("Q" . "Q") ("R" . "R") ("S" . "S") ("T" . "T")
    ("U" . "U") ("V" . "V") ("W" . "W") ("X" . "X") ("Y" . "Y")
    ("Z" . "Z")
    ;; Numbers
    ("N0" . "0") ("N1" . "1") ("N2" . "2") ("N3" . "3") ("N4" . "4")
    ("N5" . "5") ("N6" . "6") ("N7" . "7") ("N8" . "8") ("N9" . "9")
    ("NUMBER_0" . "0") ("NUMBER_1" . "1") ("NUMBER_2" . "2")
    ("NUMBER_3" . "3") ("NUMBER_4" . "4") ("NUMBER_5" . "5")
    ("NUMBER_6" . "6") ("NUMBER_7" . "7") ("NUMBER_8" . "8")
    ("NUMBER_9" . "9")
    ;; Punctuation & Symbols
    ("GRAVE" . "`") ("TILDE" . "~") ("EXCL" . "!") ("AT" . "@")
    ("HASH" . "#") ("DOLLAR" . "$") ("PERCENT" . "%") ("CARET" . "^")
    ("AMPERSAND" . "&") ("AMPS" . "&") ("ASTERISK" . "*") ("STAR" . "*")
    ("LPAR" . "(") ("RPAR" . ")") ("MINUS" . "-") ("UNDER" . "_")
    ("EQUAL" . "=") ("PLUS" . "+") ("LBKT" . "[") ("RBKT" . "]")
    ("LBRC" . "{") ("RBRC" . "}") ("BACKSLASH" . "\\") ("BSLH" . "\\")
    ("PIPE" . "|") ("SEMI" . ";") ("COLON" . ":") ("SINGLE_QUOTE" . "'")
    ("SQT" . "'") ("DQT" . "\"") ("COMMA" . ",") ("DOT" . ".")
    ("LT" . "<") ("GT" . ">") ("FSLH" . "/") ("QMARK" . "?")
    ;; Editing & Navigation
    ("SPACE" . "Space") ("RET" . "Enter") ("ENTER" . "Enter")
    ("TAB" . "Tab") ("ESC" . "Escape") ("BSPC" . "Backspace")
    ("BACKSPACE" . "Backspace") ("DEL" . "Delete") ("INS" . "Insert")
    ("CAPSLOCK" . "Caps Lock") ("CLCK" . "Caps Lock")
    ("LEFT" . "Left Arrow") ("LEFT_ARROW" . "Left Arrow")
    ("RIGHT" . "Right Arrow") ("RIGHT_ARROW" . "Right Arrow")
    ("UP" . "Up Arrow") ("UP_ARROW" . "Up Arrow")
    ("DOWN" . "Down Arrow") ("DOWN_ARROW" . "Down Arrow")
    ("HOME" . "Home") ("END" . "End")
    ("PG_UP" . "Page Up") ("PAGE_UP" . "Page Up")
    ("PG_DN" . "Page Down") ("PAGE_DOWN" . "Page Down")
    ("PSCRN" . "Print Screen")
    ;; Modifiers
    ("LSHFT" . "Left Shift") ("LEFT_SHIFT" . "Left Shift")
    ("RSHFT" . "Right Shift") ("RIGHT_SHIFT" . "Right Shift")
    ("LCTRL" . "Left Control") ("LEFT_CONTROL" . "Left Control")
    ("RCTRL" . "Right Control") ("RIGHT_CONTROL" . "Right Control")
    ("LALT" . "Left Alt/Opt") ("LEFT_ALT" . "Left Alt/Opt")
    ("RALT" . "Right Alt/Opt") ("RIGHT_ALT" . "Right Alt/Opt")
    ("LGUI" . "Left Cmd/Super") ("LEFT_GUI" . "Left Cmd/Super")
    ("LEFT_META" . "Left Cmd/Meta") ("LEFT_COMMAND" . "Left Command")
    ("RGUI" . "Right Cmd/Super") ("RIGHT_GUI" . "Right Cmd/Super")
    ("RIGHT_META" . "Right Cmd/Meta") ("RIGHT_COMMAND" . "Right Command")
    ;; Function keys
    ("F1" . "F1") ("F2" . "F2") ("F3" . "F3") ("F4" . "F4")
    ("F5" . "F5") ("F6" . "F6") ("F7" . "F7") ("F8" . "F8")
    ("F9" . "F9") ("F10" . "F10") ("F11" . "F11") ("F12" . "F12")
    ("F13" . "F13") ("F14" . "F14") ("F15" . "F15") ("F16" . "F16")
    ("F17" . "F17") ("F18" . "F18") ("F19" . "F19") ("F20" . "F20")
    ;; Media, Consumer & System
    ("C_MUTE" . "Mute") ("C_VOLUME_UP" . "Volume Up") ("C_VOL_UP" . "Volume Up")
    ("C_VOLUME_DOWN" . "Volume Down") ("C_VOL_DN" . "Volume Down")
    ("C_PLAY_PAUSE" . "Play / Pause") ("C_PP" . "Play / Pause")
    ("C_NEXT" . "Next Track") ("C_PREVIOUS" . "Previous Track")
    ("C_PREV" . "Previous Track") ("C_STOP" . "Stop")
    ("C_BRIGHTNESS_INC" . "Brightness Up") ("C_BRI_UP" . "Brightness Up")
    ("C_BRIGHTNESS_DEC" . "Brightness Down") ("C_BRI_DN" . "Brightness Down")
    ("C_AC_SCROLL_UP" . "Scroll Up (non-macOS)") ("C_AC_SCROLL_DOWN" . "Scroll Down (non-macOS)")
    ("SCRL_UP" . "Mouse Wheel Up (macOS)") ("SCRL_DOWN" . "Mouse Wheel Down (macOS)")
    ("SCRL_LEFT" . "Mouse Wheel Left") ("SCRL_RIGHT" . "Mouse Wheel Right")
    ("K_LOCK" . "Lock Screen (non-macOS)") ("LC(LG(Q))" . "Lock Screen (macOS Ctrl+Cmd+Q)")
    ("C_POWER" . "Power") ("C_SLEEP" . "Sleep"))
  "Common ZMK keycodes mapped to human-readable descriptions.")

(defconst my/zmk-keymap-modifier-keys
  '(("LCTRL" . "Left Control") ("RCTRL" . "Right Control")
    ("LSHFT" . "Left Shift")   ("RSHFT" . "Right Shift")
    ("LALT"  . "Left Alt/Opt") ("RALT"  . "Right Alt/Opt")
    ("LGUI"  . "Left Cmd/GUI") ("RGUI"  . "Right Cmd/GUI"))
  "Modifier keycodes for mod-tap (`&mt') hold positions.")

(defconst my/zmk-keymap-modifier-wrappers
  '(("None" . nil)
    ("LG(...)  Cmd / Super"           . "LG")
    ("LC(...)  Control"               . "LC")
    ("LA(...)  Alt / Option"          . "LA")
    ("LS(...)  Shift"                 . "LS")
    ("LS(LG(...))  Shift+Cmd"         . "LS(LG")
    ("LG(LA(...))  Cmd+Alt"           . "LG(LA")
    ("LC(LS(...))  Ctrl+Shift"        . "LC(LS")
    ("LC(LA(...))  Ctrl+Alt"          . "LC(LA")
    ("LC(LG(...))  Ctrl+Cmd"          . "LC(LG")
    ("RG(...)  Right Cmd"             . "RG")
    ("RC(...)  Right Ctrl"            . "RC")
    ("RA(...)  Right Alt"             . "RA")
    ("RS(...)  Right Shift"           . "RS"))
  "Modifier wrapper presets for `&kp' bindings.")

(defconst my/zmk-keymap-bt-args
  '(("BT_SEL 0" . "Select Bluetooth profile 0")
    ("BT_SEL 1" . "Select Bluetooth profile 1")
    ("BT_SEL 2" . "Select Bluetooth profile 2")
    ("BT_SEL 3" . "Select Bluetooth profile 3")
    ("BT_SEL 4" . "Select Bluetooth profile 4")
    ("BT_CLR"   . "Clear current Bluetooth profile")
    ("BT_CLR_ALL" . "Clear all Bluetooth profiles")
    ("BT_NXT"   . "Next Bluetooth profile")
    ("BT_PRV"   . "Previous Bluetooth profile")
    ("BT_DISC 0" . "Disconnect profile 0")
    ("BT_DISC 1" . "Disconnect profile 1"))
  "Arguments for `&bt'.")

(defconst my/zmk-keymap-out-args
  '(("OUT_TOG" . "Toggle USB / BLE output")
    ("OUT_USB" . "Prefer USB output")
    ("OUT_BLE" . "Prefer BLE output"))
  "Arguments for `&out'.")

(defconst my/zmk-keymap-rgb-args
  '(("RGB_TOG" . "Toggle RGB")
    ("RGB_HUI" . "Hue +") ("RGB_HUD" . "Hue -")
    ("RGB_SAI" . "Saturation +") ("RGB_SAD" . "Saturation -")
    ("RGB_BRI" . "Brightness +") ("RGB_BRD" . "Brightness -")
    ("RGB_EFF" . "Next effect") ("RGB_EFR" . "Prev effect")
    ("RGB_SPI" . "Speed +") ("RGB_SPD" . "Speed -"))
  "Arguments for `&rgb_ug'.")

(defconst my/zmk-keymap-ext-power-args
  '(("EP_TOG" . "Toggle external power")
    ("EP_ON"  . "Turn external power on")
    ("EP_OFF" . "Turn external power off"))
  "Arguments for `&ext_power'.")

(defconst my/zmk-keymap-short-labels
  '(("GRAVE" . "`") ("TILDE" . "~") ("EXCL" . "!") ("AT" . "@")
    ("HASH" . "#") ("DOLLAR" . "$") ("PERCENT" . "%") ("CARET" . "^")
    ("AMPERSAND" . "&") ("AMPS" . "&") ("ASTERISK" . "*") ("STAR" . "*")
    ("LPAR" . "(") ("RPAR" . ")") ("MINUS" . "-") ("UNDER" . "_")
    ("EQUAL" . "=") ("PLUS" . "+") ("LBKT" . "[") ("RBKT" . "]")
    ("LBRC" . "{") ("RBRC" . "}") ("BACKSLASH" . "\\") ("BSLH" . "\\")
    ("PIPE" . "|") ("SEMI" . ";") ("COLON" . ":") ("SINGLE_QUOTE" . "'")
    ("SQT" . "'") ("DQT" . "\"") ("COMMA" . ",") ("DOT" . ".")
    ("LT" . "<") ("GT" . ">") ("FSLH" . "/") ("QMARK" . "?")
    ("SPACE" . "SPC") ("RET" . "RET") ("ENTER" . "RET") ("TAB" . "TAB")
    ("ESC" . "ESC") ("BSPC" . "BSPC") ("BACKSPACE" . "BSPC")
    ("DEL" . "DEL") ("INS" . "INS") ("CAPSLOCK" . "CAPS") ("CLCK" . "CAPS")
    ("LEFT" . "←") ("LEFT_ARROW" . "←") ("RIGHT" . "→") ("RIGHT_ARROW" . "→")
    ("UP" . "↑") ("UP_ARROW" . "↑") ("DOWN" . "↓") ("DOWN_ARROW" . "↓")
    ("HOME" . "HOME") ("END" . "END") ("PG_UP" . "PGUP") ("PAGE_UP" . "PGUP")
    ("PG_DN" . "PGDN") ("PAGE_DOWN" . "PGDN")
    ("LSHFT" . "⇧L") ("LEFT_SHIFT" . "⇧L") ("RSHFT" . "⇧R") ("RIGHT_SHIFT" . "⇧R")
    ("LCTRL" . "^L") ("LEFT_CONTROL" . "^L") ("RCTRL" . "^R") ("RIGHT_CONTROL" . "^R")
    ("LALT" . "⌥L") ("LEFT_ALT" . "⌥L") ("RALT" . "⌥R") ("RIGHT_ALT" . "⌥R")
    ("LGUI" . "⌘L") ("LEFT_GUI" . "⌘L") ("LEFT_META" . "⌘L") ("LEFT_COMMAND" . "⌘L")
    ("RGUI" . "⌘R") ("RIGHT_GUI" . "⌘R") ("RIGHT_META" . "⌘R") ("RIGHT_COMMAND" . "⌘R")
    ("C_MUTE" . "MUTE") ("C_VOLUME_UP" . "VOL+") ("C_VOL_UP" . "VOL+")
    ("C_VOLUME_DOWN" . "VOL-") ("C_VOL_DN" . "VOL-")
    ("C_PLAY_PAUSE" . "PLAY") ("C_PP" . "PLAY")
    ("C_NEXT" . "NEXT") ("C_PREVIOUS" . "PREV") ("C_PREV" . "PREV")
    ("C_BRIGHTNESS_INC" . "BRI+") ("C_BRI_UP" . "BRI+")
    ("C_BRIGHTNESS_DEC" . "BRI-") ("C_BRI_DN" . "BRI-")
    ("C_AC_SCROLL_UP" . "SCR↑") ("C_AC_SCROLL_DOWN" . "SCR↓")
    ("SCRL_UP" . "SCR↑") ("SCRL_DOWN" . "SCR↓")
    ("SCRL_LEFT" . "SCR←") ("SCRL_RIGHT" . "SCR→")
    ("K_LOCK" . "LOCK") ("PSCRN" . "PSCR"))
  "Short keycap glyphs/labels for ZMK keycodes.")

;;; Everforest Palette Resolution (Cached in Memory)

(defconst my/zmk-default-light-palette
  '(("bg_dim" . "#e5dfc5") ("bg0" . "#f3ead3") ("bg1" . "#eae4ca")
    ("bg2" . "#e5dfc5") ("bg3" . "#ddd8be") ("bg4" . "#d8d3ba")
    ("bg5" . "#b9c0ab") ("bg_visual" . "#e1e4bd") ("bg_red" . "#fadbd0")
    ("bg_yellow" . "#f1e4c5") ("bg_green" . "#e5e6c5") ("bg_blue" . "#e1e7dd")
    ("bg_purple" . "#f1ddd4") ("fg" . "#5c6a72") ("red" . "#f85552")
    ("orange" . "#f57d26") ("yellow" . "#dfa000") ("green" . "#8da101")
    ("aqua" . "#35a77c") ("blue" . "#3a94c5") ("purple" . "#df69ba")
    ("grey0" . "#a6b0a0") ("grey1" . "#939f91") ("grey2" . "#829181"))
  "Fallback Everforest Light palette.")

(defconst my/zmk-default-dark-palette
  '(("bg_dim" . "#293136") ("bg0" . "#333c43") ("bg1" . "#3a464c")
    ("bg2" . "#434f55") ("bg3" . "#4d5960") ("bg4" . "#555f66")
    ("bg5" . "#5d6b66") ("bg_visual" . "#5c3f4f") ("bg_red" . "#59464c")
    ("bg_yellow" . "#55544a") ("bg_green" . "#48584e") ("bg_blue" . "#3f5865")
    ("bg_purple" . "#4e4953") ("fg" . "#d3c6aa") ("red" . "#e67e80")
    ("orange" . "#e69875") ("yellow" . "#dbbc7f") ("green" . "#a7c080")
    ("aqua" . "#83c092") ("blue" . "#7fbbb3") ("purple" . "#d699b6")
    ("grey0" . "#7a8478") ("grey1" . "#859289") ("grey2" . "#9da9a0"))
  "Fallback Everforest Dark palette.")

(defvar my/zmk--palette-cache nil
  "Cached `(MODE . PALETTE)' pair to avoid disk reads during navigation.")

(defun my/zmk--dark-theme-p ()
  "Return non-nil when the current Emacs theme is dark."
  (or (eq (car custom-enabled-themes) 'doom-everforest)
      (eq (frame-parameter nil 'background-mode) 'dark)))

(defun my/zmk--palette ()
  "Return cached Everforest palette alist matching the active theme."
  (let* ((dark (my/zmk--dark-theme-p))
         (mode (if dark "dark" "light")))
    (if (and my/zmk--palette-cache (equal (car my/zmk--palette-cache) mode))
        (cdr my/zmk--palette-cache)
      (let* ((file (expand-file-name "~/.config/everforest/palette.json"))
             (fallback (if dark my/zmk-default-dark-palette my/zmk-default-light-palette))
             (pal (if (file-readable-p file)
                      (condition-case nil
                          (let* ((json-object-type 'alist)
                                 (json-key-type 'string)
                                 (parsed (json-read-file file)))
                            (or (cdr (assoc mode parsed)) fallback))
                        (error fallback))
                    fallback)))
        (setq my/zmk--palette-cache (cons mode pal))
        pal))))

(defun my/zmk--pal (palette key)
  "Lookup color KEY in PALETTE."
  (or (cdr (assoc key palette)) "#888888"))

;;; Data Structures

(cl-defstruct (my/zmk-layer (:constructor my/zmk-layer-create))
  node-name
  display-name
  node-start
  node-end
  display-name-span
  bindings-span
  bindings
  sensor-span
  sensors
  dirty)

(cl-defstruct (my/zmk-document (:constructor my/zmk-document-create))
  file
  text
  keymap-end
  layers
  conditionals
  custom-behaviors)

;;; Devicetree Keymap Parser

(defun my/zmk--skip-ws-and-comments (str pos)
  "Advance POS in STR past whitespace, `// ...', and `/* ... */' comments."
  (let ((len (length str)))
    (while (< pos len)
      (let ((ch (aref str pos)))
        (cond
         ((memq ch '(?\s ?\t ?\n ?\r))
          (setq pos (1+ pos)))
         ((and (= ch ?/) (< (1+ pos) len) (= (aref str (1+ pos)) ?/))
          (setq pos (+ pos 2))
          (while (and (< pos len) (/= (aref str pos) ?\n))
            (setq pos (1+ pos))))
         ((and (= ch ?/) (< (1+ pos) len) (= (aref str (1+ pos)) ?*))
          (setq pos (+ pos 2))
          (while (and (< pos len)
                      (not (and (= (aref str pos) ?*)
                                (= (aref str (1+ pos)) ?/))))
            (setq pos (1+ pos)))
          (setq pos (min len (+ pos 2))))
         (t
          (setq len pos)))))
    pos))

(defun my/zmk--find-matching-brace (str open-pos)
  "Return index of the `}' matching `{' at OPEN-POS in STR, or nil."
  (let ((len (length str))
        (pos (1+ open-pos))
        (depth 1)
        (in-str nil))
    (while (and (< pos len) (> depth 0))
      (let ((ch (aref str pos)))
        (cond
         (in-str
          (cond
           ((= ch ?\\) (setq pos (+ pos 2)))
           ((= ch ?\") (setq in-str nil pos (1+ pos)))
           (t (setq pos (1+ pos)))))
         ((= ch ?\")
          (setq in-str t pos (1+ pos)))
         ((and (= ch ?/) (< (1+ pos) len) (= (aref str (1+ pos)) ?/))
          (setq pos (+ pos 2))
          (while (and (< pos len) (/= (aref str pos) ?\n))
            (setq pos (1+ pos))))
         ((and (= ch ?/) (< (1+ pos) len) (= (aref str (1+ pos)) ?*))
          (setq pos (+ pos 2))
          (while (and (< pos len)
                      (not (and (= (aref str pos) ?*)
                                (= (aref str (1+ pos)) ?/))))
            (setq pos (1+ pos)))
          (setq pos (min len (+ pos 2))))
         ((= ch ?{)
          (setq depth (1+ depth) pos (1+ pos)))
         ((= ch ?})
          (setq depth (1- depth))
          (when (> depth 0) (setq pos (1+ pos))))
         (t (setq pos (1+ pos))))))
    (when (= depth 0) pos)))

(defun my/zmk--strip-comments (str)
  "Return STR with `// ...' and `/* ... */' comments replaced by spaces."
  (let ((len (length str))
        (pos 0)
        (out nil))
    (while (< pos len)
      (let ((ch (aref str pos)))
        (cond
         ((and (= ch ?/) (< (1+ pos) len) (= (aref str (1+ pos)) ?/))
          (setq pos (+ pos 2))
          (while (and (< pos len) (/= (aref str pos) ?\n))
            (setq pos (1+ pos)))
          (push ?\s out))
         ((and (= ch ?/) (< (1+ pos) len) (= (aref str (1+ pos)) ?*))
          (setq pos (+ pos 2))
          (while (and (< pos len)
                      (not (and (= (aref str pos) ?*)
                                (= (aref str (1+ pos)) ?/))))
            (setq pos (1+ pos)))
          (setq pos (min len (+ pos 2)))
          (push ?\s out))
         (t
          (push ch out)
          (setq pos (1+ pos))))))
    (concat (nreverse out))))

(defun my/zmk--tokenize-angle-body (body)
  "Split Devicetree `< ... >' BODY into a list of ZMK binding strings.
Each binding starts with `&' and includes its subsequent arguments, keeping
parenthesized expressions like `LG(LA(SPACE))' intact."
  (let* ((clean (my/zmk--strip-comments body))
         (len (length clean))
         (pos 0)
         (tokens nil))
    (while (< pos len)
      (while (and (< pos len) (memq (aref clean pos) '(?\s ?\t ?\n ?\r)))
        (setq pos (1+ pos)))
      (when (< pos len)
        (let ((start pos)
              (paren-depth 0))
          (while (and (< pos len)
                      (or (> paren-depth 0)
                          (not (memq (aref clean pos) '(?\s ?\t ?\n ?\r)))))
            (let ((ch (aref clean pos)))
              (cond ((= ch ?\() (setq paren-depth (1+ paren-depth)))
                    ((= ch ?\)) (setq paren-depth (max 0 (1- paren-depth))))))
            (setq pos (1+ pos)))
          (push (substring clean start pos) tokens))))
    (setq tokens (nreverse tokens))
    (let ((bindings nil)
          (current nil))
      (dolist (tok tokens)
        (if (string-prefix-p "&" tok)
            (progn
              (when current
                (push (string-join (nreverse current) " ") bindings))
              (setq current (list tok)))
          (when current
            (push tok current))))
      (when current
        (push (string-join (nreverse current) " ") bindings))
      (nreverse bindings))))

(defun my/zmk--parse-sensor-bindings (body)
  "Parse a `sensor-bindings = ...;' RHS string into a list of bindings.
Handles comma-separated `<...>, <...>' and combined `<... ...>' forms."
  (let ((pos 0)
        (len (length body))
        (result nil))
    (while (< pos len)
      (if-let* ((lt (cl-position ?< body :start pos))
                (gt (cl-position ?> body :start (1+ lt))))
          (progn
            (dolist (b (my/zmk--tokenize-angle-body (substring body (1+ lt) gt)))
              (push b result))
            (setq pos (1+ gt)))
        (setq pos len)))
    (nreverse result)))

(defun my/zmk--find-named-block (str name &optional start end)
  "Find child node NAME `{' inside STR between START and END.
Returns (BLOCK-START OPEN-BRACE CLOSE-BRACE) or nil."
  (let ((pos (or start 0))
        (limit (or end (length str)))
        (rx (format "\\_<%s\\_>[ \t\r\n]*{" (regexp-quote name)))
        (found nil))
    (while (and (not found) (< pos limit))
      (setq pos (my/zmk--skip-ws-and-comments str pos))
      (when (< pos limit)
        (if (string-match rx str pos)
            (let ((mstart (match-beginning 0))
                  (mend (match-end 0)))
              (if (< mstart limit)
                  (let* ((open (1- mend))
                         (close (my/zmk--find-matching-brace str open)))
                    (if (and close (<= close limit))
                        (setq found (list mstart open close))
                      (setq pos limit)))
                (setq pos limit)))
          (setq pos limit))))
    found))

(defun my/zmk--parse-custom-behaviors (str)
  "Discover custom behaviors/macros declared in `macros' and `behaviors' blocks.
Returns an alist of (\"&name\" . (LABEL ARITY))."
  (let ((result nil))
    (dolist (section '("macros" "behaviors"))
      (when-let* ((blk (my/zmk--find-named-block str section)))
        (let ((pos (1+ (nth 1 blk)))
              (limit (nth 2 blk)))
          (while (< pos limit)
            (setq pos (my/zmk--skip-ws-and-comments str pos))
            (if (and (< pos limit)
                     (string-match
                      "\\([A-Za-z0-9_]+\\)[ \t]*:[ \t]*[A-Za-z0-9_-]+[ \t\r\n]*{"
                      str pos)
                     (= (match-beginning 0) pos))
                (let* ((label (match-string 1 str))
                       (open (1- (match-end 0)))
                       (close (my/zmk--find-matching-brace str open)))
                  (if (and close (< close limit))
                      (let* ((body (substring str (1+ open) close))
                             (cells (if (string-match "#binding-cells[ \t]*=[ \t]*<\\([0-9]+\\)>" body)
                                        (string-to-number (match-string 1 body))
                                      0))
                             (desc (if (string-match "label[ \t]*=[ \t]*\"\\([^\"]+\\)\"" body)
                                       (format "Custom: %s" (match-string 1 body))
                                     (format "Custom %s" section))))
                        (push (cons (concat "&" label) (list desc cells)) result)
                        (setq pos (1+ close)))
                    (setq pos limit)))
              (setq pos (1+ pos)))))))
    (nreverse result)))

(defun my/zmk--parse-conditionals (str)
  "Parse `conditional_layers' blocks from STR.
Returns a list of (:name NAME :if-layers (N ...) :then-layer N)."
  (let ((result nil))
    (when-let* ((blk (my/zmk--find-named-block str "conditional_layers")))
      (let ((pos (1+ (nth 1 blk)))
            (limit (nth 2 blk)))
        (while (< pos limit)
          (setq pos (my/zmk--skip-ws-and-comments str pos))
          (if (and (< pos limit)
                   (string-match "\\([A-Za-z0-9_-]+\\)[ \t\r\n]*{" str pos)
                   (= (match-beginning 0) pos))
              (let* ((name (match-string 1 str))
                     (open (1- (match-end 0)))
                     (close (my/zmk--find-matching-brace str open)))
                (if (and close (< close limit))
                    (let* ((body (substring str (1+ open) close))
                           (if-layers
                            (when (string-match "if-layers[ \t]*=[ \t]*<\\([^>]+\\)>" body)
                              (mapcar #'string-to-number
                                      (split-string (string-trim (match-string 1 body))))))
                           (then-layer
                            (when (string-match "then-layer[ \t]*=[ \t]*<\\([0-9]+\\)>" body)
                              (string-to-number (match-string 1 body)))))
                      (when (and if-layers then-layer)
                        (push (list :name name :if-layers if-layers :then-layer then-layer)
                              result))
                      (setq pos (1+ close)))
                  (setq pos limit)))
            (setq pos (1+ pos))))))
    (nreverse result)))

(defun my/zmk--parse-layer-node (str node-name node-start open-pos close-pos)
  "Parse a single layer node inside `keymap' from STR."
  (let* ((body-start (1+ open-pos))
         (body (substring str body-start close-pos))
         (display-name nil)
         (display-name-span nil)
         (bindings nil)
         (bindings-span nil)
         (sensors nil)
         (sensor-span nil))
    (when (string-match "display-name[ \t]*=[ \t]*\"\\([^\"]*\\)\"" body)
      (setq display-name (match-string 1 body)
            display-name-span (cons (+ body-start (match-beginning 1))
                                    (+ body-start (match-end 1)))))
    (when (and (null display-name)
               (string-match "label[ \t]*=[ \t]*\"\\([^\"]*\\)\"" body))
      (setq display-name (match-string 1 body)))
    (unless display-name
      (setq display-name node-name))
    (when (string-match "\\_<bindings[ \t]*=[ \t]*<\\([^>]*\\)>" body)
      (setq bindings-span (cons (+ body-start (match-beginning 1))
                                (+ body-start (match-end 1)))
            bindings (my/zmk--tokenize-angle-body (match-string 1 body))))
    (when (string-match "\\_<sensor-bindings[ \t]*=[ \t]*\\([^;]+\\);" body)
      (setq sensor-span (cons (+ body-start (match-beginning 1))
                              (+ body-start (match-end 1)))
            sensors (my/zmk--parse-sensor-bindings (match-string 1 body))))
    (my/zmk-layer-create
     :node-name node-name
     :display-name display-name
     :node-start node-start
     :node-end (1+ close-pos)
     :display-name-span display-name-span
     :bindings-span bindings-span
     :bindings bindings
     :sensor-span sensor-span
     :sensors sensors
     :dirty nil)))

(defun my/zmk-parse-string (str &optional file)
  "Parse ZMK keymap Devicetree STR into a `my/zmk-document'."
  (let ((km (my/zmk--find-named-block str "keymap")))
    (unless km
      (error "No `keymap { ... }' node found in %s" (or file "keymap")))
    (let* ((open (nth 1 km))
           (close (nth 2 km))
           (pos (1+ open))
           (layers nil))
      (while (< pos close)
        (setq pos (my/zmk--skip-ws-and-comments str pos))
        (cond
         ((>= pos close) nil)
         ((and (string-match "[A-Za-z0-9_,-]+[ \t]*=" str pos)
               (= (match-beginning 0) pos))
          (let ((semi (cl-position ?\; str :start pos :end close)))
            (setq pos (if semi (1+ semi) close))))
         ((and (string-match "\\([A-Za-z0-9_-]+\\)[ \t\r\n]*{" str pos)
               (= (match-beginning 0) pos))
          (let* ((node-name (match-string 1 str))
                 (node-start pos)
                 (nopen (1- (match-end 0)))
                 (nclose (my/zmk--find-matching-brace str nopen)))
            (if (and nclose (< nclose close))
                (progn
                  (let ((layer (my/zmk--parse-layer-node str node-name node-start nopen nclose)))
                    (when (my/zmk-layer-bindings-span layer)
                      (push layer layers)))
                  (setq pos (1+ nclose))
                  (when (and (< pos close) (= (aref str pos) ?\;))
                    (setq pos (1+ pos))))
              (setq pos close))))
         (t
          (setq pos (1+ pos)))))
      (my/zmk-document-create
       :file file
       :text str
       :keymap-end close
       :layers (nreverse layers)
       :conditionals (my/zmk--parse-conditionals str)
       :custom-behaviors (my/zmk--parse-custom-behaviors str)))))

(defun my/zmk-parse-file (file)
  "Read and parse ZMK keymap FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (my/zmk-parse-string (buffer-string) file)))

;;; Surgical Formatter & Serializer

(defun my/zmk--format-sofle-bindings (bindings)
  "Format 60 Sofle BINDINGS into neatly aligned Devicetree rows."
  (if (/= (length bindings) 60)
      (concat "\n" (string-join bindings "  ") "\n            ")
    (let* ((grid-rows
            (mapcar (lambda (row-vec)
                      (mapcar (lambda (idx)
                                (when idx (nth idx bindings)))
                              (append row-vec nil)))
                    my/zmk-keymap-sofle-grid))
           (col-widths (make-vector 14 0)))
      (dolist (row grid-rows)
        (cl-loop for cell in row
                 for col from 0
                 when cell
                 do (aset col-widths col (max (aref col-widths col) (length cell)))))
      (let ((lines
             (mapcar
              (lambda (row)
                (let ((parts nil))
                  (cl-loop for cell in row
                           for col from 0
                           for w = (aref col-widths col)
                           for pad = (cond ((= col 6) 4)
                                           ((= col 13) 0)
                                           (t 2))
                           do (if cell
                                  (push (if (= col 13)
                                            cell
                                          (concat cell (make-string (+ (- w (length cell)) pad) ?\s)))
                                        parts)
                                (push (make-string (+ w pad) ?\s) parts)))
                  (string-trim-right (apply #'concat (nreverse parts)))))
              grid-rows)))
        (concat "\n" (string-join lines "\n") "\n            ")))))

(defun my/zmk--format-sensor-bindings (sensors)
  "Format SENSORS list for Devicetree `sensor-bindings = ...;'."
  (concat "\n                "
          (mapconcat (lambda (s) (format "<%s>" s))
                     sensors
                     ",\n                ")))

(defun my/zmk-serialize-document (doc)
  "Return updated Devicetree text for DOC by surgically patching edited spans."
  (let ((edits nil)
        (new-layers nil))
    (dolist (layer (my/zmk-document-layers doc))
      (cond
       ((null (my/zmk-layer-bindings-span layer))
        (push layer new-layers))
       ((my/zmk-layer-dirty layer)
        (when-let* ((bspan (my/zmk-layer-bindings-span layer)))
          (push (list (car bspan) (cdr bspan)
                      (my/zmk--format-sofle-bindings (my/zmk-layer-bindings layer)))
                edits))
        (when-let* ((dspan (my/zmk-layer-display-name-span layer)))
          (push (list (car dspan) (cdr dspan)
                      (my/zmk-layer-display-name layer))
                edits))
        (cond
         ((and (my/zmk-layer-sensor-span layer) (my/zmk-layer-sensors layer))
          (let ((sspan (my/zmk-layer-sensor-span layer)))
            (push (list (car sspan) (cdr sspan)
                        (my/zmk--format-sensor-bindings (my/zmk-layer-sensors layer)))
                  edits)))
         ((and (null (my/zmk-layer-sensor-span layer)) (my/zmk-layer-sensors layer))
          (let ((ins (1- (my/zmk-layer-node-end layer))))
            (push (list ins ins
                        (format "\n            sensor-bindings =%s;\n        "
                                (my/zmk--format-sensor-bindings (my/zmk-layer-sensors layer))))
                  edits)))))))
    (when new-layers
      (let* ((ins (my/zmk-document-keymap-end doc))
             (rendered
              (mapconcat
               (lambda (layer)
                 (concat
                  (format "\n        %s {\n" (my/zmk-layer-node-name layer))
                  (format "            display-name = \"%s\";\n" (my/zmk-layer-display-name layer))
                  (format "            bindings = <%s>;\n"
                          (my/zmk--format-sofle-bindings (my/zmk-layer-bindings layer)))
                  (if (my/zmk-layer-sensors layer)
                      (format "\n            sensor-bindings =%s;\n"
                              (my/zmk--format-sensor-bindings (my/zmk-layer-sensors layer)))
                    "")
                  "        };\n"))
               (nreverse new-layers)
               "")))
        (push (list ins ins rendered) edits)))
    (setq edits (sort edits (lambda (a b) (> (car a) (car b)))))
    (let ((text (my/zmk-document-text doc)))
      (dolist (e edits)
        (setq text (concat (substring text 0 (nth 0 e))
                           (nth 2 e)
                           (substring text (nth 1 e)))))
      text)))

;;; Human-Readable Keycap Labeling

(defun my/zmk--short-keycode (code)
  "Convert ZMK keycode CODE (including `LG(LA(SPACE))') into (PRIMARY . SUB)."
  (let ((mods nil)
        (inner code))
    (while (string-match "^\\([LR][GSCA]\\)(\\(.*\\))$" inner)
      (let ((m (match-string 1 inner)))
        (push (pcase m
                ("LG" "⌘") ("RG" "⌘")
                ("LC" "^") ("RC" "^")
                ("LA" "⌥") ("RA" "⌥")
                ("LS" "⇧") ("RS" "⇧")
                (_ m))
              mods)
        (setq inner (match-string 2 inner))))
    (let ((primary
           (or (cdr (assoc inner my/zmk-keymap-short-labels))
               (and (string-match "^N\\([0-9]\\)$" inner) (match-string 1 inner))
               (and (string-match "^NUMBER_\\([0-9]\\)$" inner) (match-string 1 inner))
               (if (> (length inner) 8)
                   (substring inner 0 8)
                 inner))))
      (cons primary (when mods (apply #'concat (nreverse mods)))))))

(defun my/zmk--layer-label (doc layer-arg)
  "Return a short display name for LAYER-ARG (index string or name) in DOC."
  (let ((idx (string-to-number layer-arg)))
    (if-let* ((layer (and (string-match-p "^[0-9]+$" layer-arg)
                          (nth idx (my/zmk-document-layers doc)))))
        (my/zmk-layer-display-name layer)
      layer-arg)))

(defun my/zmk--format-keycap-lines (doc binding)
  "Return plist (:top STR :bot STR :kind SYM :face FACE) for BINDING in DOC."
  (let* ((parts (split-string (string-trim (or binding "&none"))))
         (beh (car parts))
         (args (cdr parts)))
    (pcase beh
      ("&trans"
       (list :top "▽" :bot "" :kind 'trans :face 'my/zmk-keymap-trans))
      ("&none"
       (list :top "·" :bot "" :kind 'none :face 'my/zmk-keymap-none))
      ("&kp"
       (let ((k (my/zmk--short-keycode (or (car args) ""))))
         (list :top (car k)
               :bot (or (cdr k) "")
               :kind (if (cdr k) 'modtap 'kp)
               :face (if (cdr k) 'my/zmk-keymap-modtap 'my/zmk-keymap-kp))))
      ("&mt"
       (let ((hold (car (my/zmk--short-keycode (or (nth 0 args) ""))))
             (tap  (car (my/zmk--short-keycode (or (nth 1 args) "")))))
         (list :top tap :bot (concat "H:" hold) :kind 'modtap :face 'my/zmk-keymap-modtap)))
      ((or "&mo" "&to" "&tog" "&sl")
       (let ((lname (my/zmk--layer-label doc (or (car args) ""))))
         (list :top lname :bot (upcase (substring beh 1)) :kind 'layer :face 'my/zmk-keymap-layer)))
      ("&lt"
       (let ((lname (my/zmk--layer-label doc (or (nth 0 args) "")))
             (tap (car (my/zmk--short-keycode (or (nth 1 args) "")))))
         (list :top tap :bot lname :kind 'layer :face 'my/zmk-keymap-layer)))
      ((or "&sk" "&kt")
       (let ((k (car (my/zmk--short-keycode (or (car args) "")))))
         (list :top k :bot (upcase (substring beh 1)) :kind 'modtap :face 'my/zmk-keymap-modtap)))
      ("&bt"
       (let ((sub (nth 0 args))
             (num (nth 1 args)))
         (list :top (if num (format "BT %s" num)
                      (replace-regexp-in-string "^BT_" "" (or sub "BT")))
               :bot "BT"
               :kind 'special
               :face 'my/zmk-keymap-special)))
      ("&out"
       (list :top (replace-regexp-in-string "^OUT_" "" (or (car args) ""))
             :bot "OUT"
             :kind 'special
             :face 'my/zmk-keymap-special))
      ("&rgb_ug"
       (list :top (replace-regexp-in-string "^RGB_" "" (or (car args) ""))
             :bot "RGB"
             :kind 'special
             :face 'my/zmk-keymap-special))
      ("&ext_power"
       (list :top (replace-regexp-in-string "^EP_" "" (or (car args) ""))
             :bot "PWR"
             :kind 'special
             :face 'my/zmk-keymap-special))
      ("&bootloader"
       (list :top "BOOT" :bot "UF2" :kind 'special :face 'my/zmk-keymap-special))
      ("&sys_reset"
       (list :top "RESET" :bot "SYS" :kind 'special :face 'my/zmk-keymap-special))
      (_
       (let ((name (if (string-prefix-p "&" (or beh ""))
                       (substring beh 1)
                     (or beh ""))))
         (list :top name
               :bot (if args (string-join args " ") "MACRO")
               :kind 'macro
               :face 'my/zmk-keymap-macro))))))

(defun my/zmk--fit-center (str width)
  "Center-pad or truncate STR to exact WIDTH characters."
  (let* ((s (or str ""))
         (len (length s)))
    (cond
     ((> len width) (substring s 0 width))
     ((= len width) s)
     (t
      (let* ((rem (- width len))
             (left (/ rem 2))
             (right (- rem left)))
        (concat (make-string left ?\s) s (make-string right ?\s)))))))

;;; Buffer-Local State & Strip Cache

(defvar-local my/zmk--doc nil)
(defvar-local my/zmk--layer-index 0)
(defvar-local my/zmk--selected 0)       ; 0..59 keys, 60 left enc, 61 right enc
(defvar-local my/zmk--yank-ring nil)
(defvar-local my/zmk--swap-source nil)  ; nil or (LAYER-IDX . KEY-IDX)
(defvar-local my/zmk--undo-stack nil)
(defvar-local my/zmk--redo-stack nil)
(defvar-local my/zmk--modified nil)
(defvar-local my/zmk--edit-rev 0)

;; Incremental SVG strip rendering state
(defvar-local my/zmk--svg-cache nil)         ; hash-table for cached strip images
(defvar-local my/zmk--svg-layout nil)        ; (SCALE COL-PX LEFT-PAD)
(defvar-local my/zmk--svg-strip-pos nil)     ; hash-table key -> buffer point
(defvar-local my/zmk--svg-tab-hitboxes nil)  ; list of (LAYER-IDX X0 X1) in header units
(defvar-local my/zmk--svg-rendered-layer nil)
(defvar-local my/zmk--svg-rendered-sel nil)
(defvar-local my/zmk--svg-rendered-swap nil)
(defvar-local my/zmk--svg-rendered-mod nil)
(defvar-local my/zmk--svg-rendered-rev nil)
(defvar-local my/zmk--resize-timer nil)

;;; Undo / Redo Helpers

(defun my/zmk--snapshot-state ()
  "Capture a deep copy of editable layer data for undo/redo."
  (list :layer-index my/zmk--layer-index
        :selected my/zmk--selected
        :modified my/zmk--modified
        :layers
        (mapcar (lambda (l)
                  (my/zmk-layer-create
                   :node-name (my/zmk-layer-node-name l)
                   :display-name (my/zmk-layer-display-name l)
                   :node-start (my/zmk-layer-node-start l)
                   :node-end (my/zmk-layer-node-end l)
                   :display-name-span (copy-tree (my/zmk-layer-display-name-span l))
                   :bindings-span (copy-tree (my/zmk-layer-bindings-span l))
                   :bindings (copy-sequence (my/zmk-layer-bindings l))
                   :sensor-span (copy-tree (my/zmk-layer-sensor-span l))
                   :sensors (copy-sequence (my/zmk-layer-sensors l))
                   :dirty (my/zmk-layer-dirty l)))
                (my/zmk-document-layers my/zmk--doc))))

(defun my/zmk--restore-snapshot (snap)
  "Restore editor state from SNAP."
  (setf (my/zmk-document-layers my/zmk--doc) (plist-get snap :layers))
  (setq my/zmk--layer-index (min (plist-get snap :layer-index)
                                 (max 0 (1- (length (my/zmk-document-layers my/zmk--doc)))))
        my/zmk--selected (plist-get snap :selected)
        my/zmk--modified (plist-get snap :modified)
        my/zmk--edit-rev (1+ my/zmk--edit-rev))
  (my/zmk--render))

(defun my/zmk--push-undo ()
  "Push current state onto the undo stack and clear redo."
  (push (my/zmk--snapshot-state) my/zmk--undo-stack)
  (setq my/zmk--redo-stack nil))

(defun my/zmk--current-layer ()
  "Return the currently selected `my/zmk-layer'."
  (nth my/zmk--layer-index (my/zmk-document-layers my/zmk--doc)))

(defun my/zmk--slot-binding (layer slot)
  "Get the ZMK binding string for SLOT (0..61) in LAYER."
  (cond
   ((< slot 60) (nth slot (my/zmk-layer-bindings layer)))
   ((= slot 60) (nth 0 (my/zmk-layer-sensors layer)))
   ((= slot 61) (nth 1 (my/zmk-layer-sensors layer)))))

(defun my/zmk--set-slot-binding (layer slot value)
  "Mutate SLOT (0..61) in LAYER to VALUE and mark dirty."
  (cond
   ((< slot 60)
    (setf (nth slot (my/zmk-layer-bindings layer)) value))
   ((or (= slot 60) (= slot 61))
    (let ((idx (- slot 60))
          (sensors (or (my/zmk-layer-sensors layer)
                       (list "&inc_dec_kp C_VOLUME_DOWN C_VOLUME_UP"
                             "&inc_dec_kp PG_UP PG_DN"))))
      (while (<= (length sensors) idx)
        (setq sensors (append sensors (list "&inc_dec_kp PG_UP PG_DN"))))
      (setf (nth idx sensors) value)
      (setf (my/zmk-layer-sensors layer) sensors))))
  (setf (my/zmk-layer-dirty layer) t)
  (setq my/zmk--modified t
        my/zmk--edit-rev (1+ my/zmk--edit-rev)))

;;; Cached Column-Sliced SVG Renderer (Fast 60fps Navigation)

(defun my/zmk--xml-escape (str)
  "Escape STR for safe inclusion in SVG XML text or attributes."
  (let ((s (or str "")))
    (setq s (replace-regexp-in-string "&" "&amp;" s t t))
    (setq s (replace-regexp-in-string "<" "&lt;" s t t))
    (setq s (replace-regexp-in-string ">" "&gt;" s t t))
    (setq s (replace-regexp-in-string "\"" "&quot;" s t t))
    s))

(defun my/zmk--svg-key-colors (palette kind selected swap-src dark)
  "Return plist (:fill :bevel :stroke :stroke-w :dash :top :bot) for KIND."
  (let* ((fill (pcase kind
                 ('kp      (my/zmk--pal palette (if dark "bg2" "bg0")))
                 ('modtap  (my/zmk--pal palette "bg_purple"))
                 ('layer   (my/zmk--pal palette "bg_green"))
                 ('special (my/zmk--pal palette "bg_blue"))
                 ('macro   (my/zmk--pal palette "bg_yellow"))
                 ('trans   (my/zmk--pal palette "bg1"))
                 ('none    (my/zmk--pal palette "bg_dim"))
                 (_        (my/zmk--pal palette "bg0"))))
         (bevel (pcase kind
                  ((or 'trans 'none) nil)
                  (_ (my/zmk--pal palette (if dark "bg_dim" "bg4")))))
         (stroke (cond
                  (selected (my/zmk--pal palette "aqua"))
                  (swap-src (my/zmk--pal palette "orange"))
                  (t (my/zmk--pal palette "bg5"))))
         (top-fg (pcase kind
                   ('layer   (my/zmk--pal palette "green"))
                   ('special (my/zmk--pal palette "blue"))
                   ('macro   (my/zmk--pal palette "orange"))
                   ('trans   (my/zmk--pal palette "grey0"))
                   ('none    (my/zmk--pal palette "grey0"))
                   (_        (my/zmk--pal palette "fg"))))
         (bot-fg (pcase kind
                   ('layer   (my/zmk--pal palette "aqua"))
                   ('modtap  (my/zmk--pal palette "purple"))
                   ('special (my/zmk--pal palette "grey2"))
                   ('macro   (my/zmk--pal palette "yellow"))
                   (_        (my/zmk--pal palette "grey1")))))
    (list :fill fill
          :bevel bevel
          :stroke stroke
          :stroke-w (cond (selected 2.6) (swap-src 2.2) (t 1.2))
          :dash (cond (swap-src "5,3") ((eq kind 'trans) "3,3") (t nil))
          :top top-fg
          :bot bot-fg)))

(defun my/zmk--svg-font-size (str)
  "Choose crisp font size in logical units for keycap legend STR."
  (let ((len (length (or str ""))))
    (cond
     ((<= len 2) 15.5)
     ((<= len 4) 12.5)
     ((<= len 6) 10.5)
     (t 9.5))))

(defun my/zmk--col-key-geom (row col)
  "Return `(Y H)' in column-strip logical units for ROW (0..4) and COL (0..13)."
  (let* ((pitch-y 62)
         (kh (if (and (= row 4) (or (= col 6) (= col 7))) 60 54))
         (stagger (aref my/zmk-svg-col-stagger col))
         (thumb-extra (if (= row 4)
                          (pcase col
                            ((or 2 11) 6)
                            ((or 3 10) 8)
                            ((or 4 9)  12)
                            ((or 5 8)  16)
                            ((or 6 7)  18)
                            (_ 10))
                        0))
         (y (+ 22 (* row pitch-y) stagger thumb-extra)))
    (cons y kh)))

(defun my/zmk--svg-layout-metrics ()
  "Compute `(SCALE COL-PX LEFT-PAD)' with exact integer strip pixel widths.
Uses window width and frame height so transient/Vertico popups do not force
unnecessary full board resizes."
  (let* ((win (or (get-buffer-window (current-buffer) t) (selected-window)))
         (win-w (max 560 (- (window-body-width win t) 32)))
         (frame-h (max 420 (- (frame-pixel-height (window-frame win)) 110)))
         (total-h (+ my/zmk-svg-header-h my/zmk-svg-plate-h
                     my/zmk-svg-enc-h my/zmk-svg-insp-h))
         (raw-scale (min (/ (float win-w) (float my/zmk-svg-board-w))
                         (/ (float frame-h) (float total-h))
                         1.35))
         ;; Quantize column width to an exact integer pixel to prevent strip seams.
         (col-px (max 42 (floor (* my/zmk-svg-col-w raw-scale))))
         (scale (/ (float col-px) (float my/zmk-svg-col-w)))
         (board-px (round (* my/zmk-svg-board-w scale)))
         (left-pad (max 8 (/ (- (window-body-width win t) board-px) 2))))
    (list scale col-px left-pad)))

(defun my/zmk--px (units scale)
  "Convert logical SVG UNITS to exact integer display pixels at SCALE."
  (max 1 (round (* units scale))))

(defun my/zmk--make-svg-img (svg-str)
  "Create a non-font-scaled Emacs SVG image from SVG-STR."
  (create-image svg-str 'svg t :scale 1 :ascent 'center))

(defconst my/zmk--svg-style
  "<style>
    text { font-family: 'Maple Mono NF', 'SF Mono', -apple-system, sans-serif; }
    .title { font-weight: 700; font-size: 14px; }
    .tab { font-weight: 600; font-size: 12px; }
    .key-top { font-weight: 700; }
    .key-bot { font-weight: 600; font-size: 9.5px; }
    .enc-title { font-weight: 700; font-size: 11px; }
    .enc-val { font-weight: 600; font-size: 12px; }
    .insp-label { font-weight: 700; font-size: 12.5px; }
    .insp-code { font-weight: 600; font-size: 12.5px; }
    .hint { font-weight: 400; font-size: 11px; }
  </style>"
  "Shared SVG CSS styles.")

(defun my/zmk--build-header-svg (doc layer-idx modified scale)
  "Build `(SVG-STR . TAB-HITBOXES)' for the top layer-tab header strip."
  (let* ((palette (my/zmk--palette))
         (bg (or (and (display-graphic-p) (face-background 'default nil t))
                 (my/zmk--pal palette "bg0")))
         (fg (my/zmk--pal palette "fg"))
         (muted (my/zmk--pal palette "grey1"))
         (aqua (my/zmk--pal palette "aqua"))
         (orange (my/zmk--pal palette "orange"))
         (border (my/zmk--pal palette "bg4"))
         (W my/zmk-svg-board-w)
         (H my/zmk-svg-header-h)
         (parts nil)
         (tabs nil))
    (cl-flet ((emit (s) (push s parts)))
      (emit (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\">"
                    W H (my/zmk--px W scale) (my/zmk--px H scale)))
      (emit my/zmk--svg-style)
      (emit (format "<text x=\"10\" y=\"30\" class=\"title\" fill=\"%s\" dominant-baseline=\"central\">Sofle ZMK</text>" fg))
      (let ((tx 110))
        (cl-loop for l in (my/zmk-document-layers doc)
                 for i from 0
                 for name = (format "%d  %s" i (my/zmk-layer-display-name l))
                 for tw = (max 74 (+ 24 (* 7 (length name))))
                 for active = (= i layer-idx)
                 for tfill = (if active aqua (my/zmk--pal palette "bg2"))
                 for tfg = (if active bg fg)
                 do
                 (emit (format "<rect x=\"%d\" y=\"16\" width=\"%d\" height=\"28\" rx=\"14\" fill=\"%s\" stroke=\"%s\" stroke-width=\"1\"/>"
                               tx tw tfill (if active aqua border)))
                 (emit (format "<text x=\"%d\" y=\"30\" class=\"tab\" fill=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\">%s</text>"
                               (+ tx (/ tw 2)) tfg (my/zmk--xml-escape name)))
                 (push (list i tx (+ tx tw)) tabs)
                 (setq tx (+ tx tw 10)))
        (when-let* ((conds (my/zmk-document-conditionals doc)))
          (let ((note (mapconcat
                       (lambda (c)
                         (let ((ifs (mapconcat (lambda (n) (my/zmk--layer-label doc (number-to-string n)))
                                               (plist-get c :if-layers) " + "))
                               (th (my/zmk--layer-label doc (number-to-string (plist-get c :then-layer)))))
                           (format "%s → %s" ifs th)))
                       conds ", ")))
            (emit (format "<text x=\"%d\" y=\"30\" class=\"hint\" fill=\"%s\" dominant-baseline=\"central\">%s</text>"
                          (+ tx 8) muted (my/zmk--xml-escape note)))))
        (when modified
          (emit (format "<rect x=\"%d\" y=\"17\" width=\"88\" height=\"26\" rx=\"13\" fill=\"%s\" stroke=\"%s\" stroke-width=\"1.2\"/>"
                        (- W 92) (my/zmk--pal palette "bg_yellow") orange))
          (emit (format "<text x=\"%d\" y=\"30\" class=\"tab\" fill=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\">modified</text>"
                        (- W 48) orange))))
      (emit "</svg>"))
    (cons (apply #'concat (nreverse parts)) (nreverse tabs))))

(defun my/zmk--build-plate-cap-svg (side scale)
  "Build SVG for a rounded plate endcap: SIDE is `ll', `lr', `rl', `rr', or `gap'."
  (let* ((palette (my/zmk--palette))
         (plate (my/zmk--pal palette "bg1"))
         (border (my/zmk--pal palette "bg4"))
         (H my/zmk-svg-plate-h)
         (hp (my/zmk--px H scale)))
    (pcase side
      ('gap
       (let ((W my/zmk-svg-split-gap-w))
         (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\"/>"
                 W H (my/zmk--px W scale) hp)))
      ((or 'll 'rl)
       (let* ((W (if (eq side 'll) my/zmk-svg-cap-outer-w my/zmk-svg-cap-inner-w))
              (r (min 18 (- W 1))))
         (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\">
  <path d=\"M %d,0.6 L %d,0.6 Q 0.6,0.6 0.6,%d L 0.6,%d Q 0.6,%0.1f %d,%0.1f L %d,%0.1f Z\" fill=\"%s\" stroke=\"none\"/>
  <path d=\"M %d,0.6 L %d,0.6 Q 0.6,0.6 0.6,%d L 0.6,%d Q 0.6,%0.1f %d,%0.1f L %d,%0.1f\" fill=\"none\" stroke=\"%s\" stroke-width=\"1.2\"/>
</svg>"
                 W H (my/zmk--px W scale) hp
                 W r r (- H r) (- H 0.6) r (- H 0.6) W (- H 0.6) plate
                 W r r (- H r) (- H 0.6) r (- H 0.6) W (- H 0.6) border)))
      ((or 'lr 'rr)
       (let* ((W (if (eq side 'rr) my/zmk-svg-cap-outer-w my/zmk-svg-cap-inner-w))
              (r (min 18 (- W 1)))
              (rx (- W 0.6)))
         (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\">
  <path d=\"M 0,0.6 L %0.1f,0.6 Q %0.1f,0.6 %0.1f,%d L %0.1f,%d Q %0.1f,%0.1f %0.1f,%0.1f L 0,%0.1f Z\" fill=\"%s\" stroke=\"none\"/>
  <path d=\"M 0,0.6 L %0.1f,0.6 Q %0.1f,0.6 %0.1f,%d L %0.1f,%d Q %0.1f,%0.1f %0.1f,%0.1f L 0,%0.1f\" fill=\"none\" stroke=\"%s\" stroke-width=\"1.2\"/>
</svg>"
                 W H (my/zmk--px W scale) hp
                 (- W r) rx rx r rx (- H r) rx (- H 0.6) (- W r) (- H 0.6) (- H 0.6) plate
                 (- W r) rx rx r rx (- H r) rx (- H 0.6) (- W r) (- H 0.6) (- H 0.6) border))))))

(defun my/zmk--build-column-svg (doc layer-idx col selected swap-source scale col-px)
  "Build SVG string for a single keyboard column COL (0..13)."
  (let* ((palette (my/zmk--palette))
         (dark (my/zmk--dark-theme-p))
         (layer (nth layer-idx (my/zmk-document-layers doc)))
         (plate (my/zmk--pal palette "bg1"))
         (border (my/zmk--pal palette "bg4"))
         (muted (my/zmk--pal palette "grey1"))
         (aqua (my/zmk--pal palette "aqua"))
         (W my/zmk-svg-col-w)
         (H my/zmk-svg-plate-h)
         (parts nil))
    (cl-flet ((emit (s) (push s parts)))
      (emit (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\">"
                    W H col-px (my/zmk--px H scale)))
      (emit my/zmk--svg-style)
      ;; Plate background slice + top/bottom plate borders
      (emit (format "<rect x=\"0\" y=\"0.6\" width=\"%d\" height=\"%.1f\" fill=\"%s\"/>"
                    W (- H 1.2) plate))
      (emit (format "<line x1=\"0\" y1=\"0.6\" x2=\"%d\" y2=\"0.6\" stroke=\"%s\" stroke-width=\"1.2\"/>"
                    W border))
      (emit (format "<line x1=\"0\" y1=\"%.1f\" x2=\"%d\" y2=\"%.1f\" stroke=\"%s\" stroke-width=\"1.2\"/>"
                    (- H 0.6) W (- H 0.6) border))
      ;; Subtle LEFT / RIGHT label on outer columns
      (when (= col 0)
        (emit (format "<text x=\"6\" y=\"15\" class=\"hint\" fill=\"%s\">LEFT</text>" muted)))
      (when (= col 13)
        (emit (format "<text x=\"%d\" y=\"15\" class=\"hint\" fill=\"%s\" text-anchor=\"end\">RIGHT</text>"
                      (- W 6) muted)))
      ;; Keycaps in this column
      (cl-loop for row from 0 below 5
               for slot = (aref (nth row my/zmk-keymap-sofle-grid) col)
               when slot
               do
               (let* ((geom (my/zmk--col-key-geom row col))
                      (x 4) (y (car geom)) (w 58) (h (cdr geom))
                      (binding (my/zmk--slot-binding layer slot))
                      (info (my/zmk--format-keycap-lines doc binding))
                      (is-sel (eql slot selected))
                      (is-swap (and swap-source
                                    (eql (car swap-source) layer-idx)
                                    (eql (cdr swap-source) slot)))
                      (is-enc-btn (or (= slot 42) (= slot 43)))
                      (colors (my/zmk--svg-key-colors
                               palette (plist-get info :kind) is-sel is-swap dark))
                      (rx (if is-enc-btn 26 9))
                      (top (plist-get info :top))
                      (bot (plist-get info :bot))
                      (has-bot (and bot (not (string-empty-p bot))))
                      (cx (+ x (/ w 2.0)))
                      (top-y (if has-bot (+ y (* h 0.39)) (+ y (* h 0.51))))
                      (bot-y (+ y (* h 0.76))))
                 (when is-sel
                   (emit (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" rx=\"%d\" fill=\"none\" stroke=\"%s\" stroke-opacity=\"0.35\" stroke-width=\"5\"/>"
                                 (- x 2) (- y 2) (+ w 4) (+ h 4) (+ rx 2) aqua)))
                 (when-let* ((bevel (plist-get colors :bevel)))
                   (emit (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" rx=\"%d\" fill=\"%s\"/>"
                                 x (+ y 3) w h rx bevel)))
                 (emit (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" rx=\"%d\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%.1f\"%s/>"
                               x y w h rx
                               (plist-get colors :fill)
                               (plist-get colors :stroke)
                               (plist-get colors :stroke-w)
                               (if-let* ((d (plist-get colors :dash)))
                                   (format " stroke-dasharray=\"%s\"" d)
                                 "")))
                 (when is-enc-btn
                   (emit (format "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"21\" fill=\"none\" stroke=\"%s\" stroke-opacity=\"0.45\" stroke-width=\"1\" stroke-dasharray=\"2,3\"/>"
                                 cx (+ y (/ h 2.0)) muted)))
                 (emit (format "<text x=\"%.1f\" y=\"%.1f\" class=\"key-top\" font-size=\"%.1f\" fill=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\">%s</text>"
                               cx top-y (my/zmk--svg-font-size top)
                               (plist-get colors :top)
                               (my/zmk--xml-escape top)))
                 (when has-bot
                   (emit (format "<text x=\"%.1f\" y=\"%.1f\" class=\"key-bot\" fill=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\">%s</text>"
                                 cx bot-y
                                 (plist-get colors :bot)
                                 (my/zmk--xml-escape bot))))))
      (emit "</svg>"))
    (apply #'concat (nreverse parts))))

(defun my/zmk--build-encoder-svg (layer slot selected scale)
  "Build SVG for rotary encoder card SLOT (60 or 61)."
  (let* ((palette (my/zmk--palette))
         (bg (or (and (display-graphic-p) (face-background 'default nil t))
                 (my/zmk--pal palette "bg0")))
         (plate (my/zmk--pal palette "bg1"))
         (border (my/zmk--pal palette "bg4"))
         (muted (my/zmk--pal palette "grey1"))
         (aqua (my/zmk--pal palette "aqua"))
         (blue (my/zmk--pal palette "blue"))
         (W my/zmk-svg-half-w)
         (H my/zmk-svg-enc-h)
         (title (if (= slot 60) "LEFT ENCODER TWIST" "RIGHT ENCODER TWIST"))
         (binding (my/zmk--slot-binding layer slot))
         (is-sel (eql slot selected))
         (text (if binding
                   (let* ((p (split-string (string-trim binding)))
                          (cw  (if (nth 1 p) (car (my/zmk--short-keycode (nth 1 p))) "-"))
                          (ccw (if (nth 2 p) (car (my/zmk--short-keycode (nth 2 p))) "-")))
                     (if (member (car p) '("&inc_dec_kp" "&scroll_encoder"))
                         (format "CW  %s      CCW  %s" cw ccw)
                       binding))
                 "Not configured on this layer")))
    (concat
     (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\">"
             W H (my/zmk--px W scale) (my/zmk--px H scale))
     my/zmk--svg-style
     (if is-sel
         (format "<rect x=\"2\" y=\"10\" width=\"%d\" height=\"44\" rx=\"13\" fill=\"none\" stroke=\"%s\" stroke-opacity=\"0.35\" stroke-width=\"5\"/>"
                 (- W 4) aqua)
       "")
     (format "<rect x=\"4\" y=\"12\" width=\"%d\" height=\"40\" rx=\"11\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%.1f\"/>"
             (- W 8) plate (if is-sel aqua border) (if is-sel 2.4 1.2))
     (format "<circle cx=\"28\" cy=\"32\" r=\"10\" fill=\"%s\" stroke=\"%s\" stroke-width=\"1.4\"/>"
             bg (if is-sel aqua muted))
     (format "<line x1=\"28\" y1=\"32\" x2=\"28\" y2=\"25\" stroke=\"%s\" stroke-width=\"1.8\" stroke-linecap=\"round\"/>"
             (if is-sel aqua muted))
     (format "<text x=\"48\" y=\"32\" class=\"enc-title\" fill=\"%s\" dominant-baseline=\"central\">%s</text>"
             muted title)
     (format "<text x=\"%d\" y=\"32\" class=\"enc-val\" fill=\"%s\" text-anchor=\"end\" dominant-baseline=\"central\">%s</text>"
             (- W 20) (if binding blue muted) (my/zmk--xml-escape text))
     "</svg>")))

(defun my/zmk--build-enc-gap-svg (scale)
  "Build spacer SVG between the two encoder cards."
  (let ((W my/zmk-svg-split-gap-w)
        (H my/zmk-svg-enc-h))
    (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\"/>"
            W H (my/zmk--px W scale) (my/zmk--px H scale))))

(defun my/zmk--build-inspector-svg (layer selected swap-source scale)
  "Build SVG for the bottom inspector and shortcut bar."
  (let* ((palette (my/zmk--palette))
         (bg-dim (my/zmk--pal palette "bg_dim"))
         (border (my/zmk--pal palette "bg4"))
         (fg (my/zmk--pal palette "fg"))
         (muted (my/zmk--pal palette "grey1"))
         (aqua (my/zmk--pal palette "aqua"))
         (orange (my/zmk--pal palette "orange"))
         (W my/zmk-svg-board-w)
         (H my/zmk-svg-insp-h)
         (binding (or (my/zmk--slot-binding layer selected) "(none)"))
         (pos-label (cond ((= selected 60) "Left Encoder Twist (sensor 0)")
                          ((= selected 61) "Right Encoder Twist (sensor 1)")
                          ((= selected 42) "Key #42 · Left Encoder Press")
                          ((= selected 43) "Key #43 · Right Encoder Press")
                          (t (format "Key #%d" selected)))))
    (concat
     (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %d %d\" width=\"%d\" height=\"%d\">"
             W H (my/zmk--px W scale) (my/zmk--px H scale))
     my/zmk--svg-style
     (format "<rect x=\"2\" y=\"10\" width=\"%d\" height=\"52\" rx=\"11\" fill=\"%s\" stroke=\"%s\" stroke-width=\"1\"/>"
             (- W 4) bg-dim border)
     (format "<text x=\"18\" y=\"28\" class=\"insp-label\" fill=\"%s\" dominant-baseline=\"central\">%s</text>"
             fg (my/zmk--xml-escape pos-label))
     (format "<text x=\"%d\" y=\"28\" class=\"insp-code\" fill=\"%s\" dominant-baseline=\"central\">%s</text>"
             (if (>= selected 42) 265 105) aqua (my/zmk--xml-escape binding))
     (if swap-source
         (format "<text x=\"%d\" y=\"28\" class=\"tab\" fill=\"%s\" text-anchor=\"end\" dominant-baseline=\"central\">SWAP L%d #%d → move &amp; press s/RET (ESC cancels)</text>"
                 (- W 18) orange (car swap-source) (cdr swap-source))
       (if-let* ((blabel (my/zmk--latest-build-label)))
           (format "<text x=\"%d\" y=\"28\" class=\"hint\" fill=\"%s\" text-anchor=\"end\" dominant-baseline=\"central\">%s</text>"
                   (- W 18) muted (my/zmk--xml-escape blabel))
         ""))
     (format "<text x=\"18\" y=\"49\" class=\"hint\" fill=\"%s\" dominant-baseline=\"central\">hjkl move  ·  H/L or 1-9 layer  ·  RET/c edit  ·  R raw  ·  y/p copy  ·  s swap  ·  t &amp;trans  ·  x &amp;none  ·  u/C-r undo  ·  w save  ·  b build  ·  P publish  ·  ? menu</text>"
             muted)
     "</svg>")))

(defun my/zmk--cached-strip (key builder)
  "Lookup image KEY in `my/zmk--svg-cache', or compute via BUILDER."
  (unless my/zmk--svg-cache
    (setq my/zmk--svg-cache (make-hash-table :test 'equal)))
  (or (gethash key my/zmk--svg-cache)
      (let ((img (my/zmk--make-svg-img (funcall builder))))
        (puthash key img my/zmk--svg-cache)
        img)))

(defun my/zmk--col-of-slot (slot)
  "Return column index 0..13 for key SLOT (0..59), or nil for encoders."
  (when (and (integerp slot) (>= slot 0) (< slot 60))
    (cdr (my/zmk--grid-coords-for-slot slot))))

(defun my/zmk--swap-slot-in-layer (layer-idx swap-source)
  "Return swap source key slot if SWAP-SOURCE belongs to LAYER-IDX, else nil."
  (when (and swap-source (eql (car swap-source) layer-idx))
    (cdr swap-source)))

(defun my/zmk--col-image (col)
  "Return cached SVG image for column COL on the current layer and selection."
  (let* ((scale (nth 0 my/zmk--svg-layout))
         (col-px (nth 1 my/zmk--svg-layout))
         (sel-in-col (when (eql (my/zmk--col-of-slot my/zmk--selected) col)
                       my/zmk--selected))
         (swap-slot (my/zmk--swap-slot-in-layer my/zmk--layer-index my/zmk--swap-source))
         (swap-in-col (when (eql (my/zmk--col-of-slot swap-slot) col)
                        swap-slot))
         (key (list 'col my/zmk--edit-rev my/zmk--layer-index col
                    sel-in-col swap-in-col col-px (my/zmk--dark-theme-p))))
    (my/zmk--cached-strip
     key
     (lambda ()
       (my/zmk--build-column-svg
        my/zmk--doc my/zmk--layer-index col sel-in-col my/zmk--swap-source
        scale col-px)))))

(defun my/zmk--enc-image (slot)
  "Return cached SVG image for encoder SLOT (60 or 61)."
  (let* ((scale (nth 0 my/zmk--svg-layout))
         (col-px (nth 1 my/zmk--svg-layout))
         (is-sel (eql my/zmk--selected slot))
         (key (list 'enc my/zmk--edit-rev my/zmk--layer-index slot
                    is-sel col-px (my/zmk--dark-theme-p))))
    (my/zmk--cached-strip
     key
     (lambda ()
       (my/zmk--build-encoder-svg (my/zmk--current-layer) slot my/zmk--selected scale)))))

(defun my/zmk--header-image ()
  "Return cached SVG image for the top layer-tab header and update tab hitboxes."
  (let* ((scale (nth 0 my/zmk--svg-layout))
         (col-px (nth 1 my/zmk--svg-layout))
         (key (list 'hdr my/zmk--edit-rev my/zmk--layer-index
                    my/zmk--modified col-px (my/zmk--dark-theme-p)))
         (res (my/zmk--build-header-svg
               my/zmk--doc my/zmk--layer-index my/zmk--modified scale)))
    (setq my/zmk--svg-tab-hitboxes (cdr res))
    (my/zmk--cached-strip key (lambda () (car res)))))

(defun my/zmk--inspector-image ()
  "Return cached SVG image for the bottom inspector strip."
  (let* ((scale (nth 0 my/zmk--svg-layout))
         (col-px (nth 1 my/zmk--svg-layout))
         (key (list 'insp my/zmk--edit-rev my/zmk--layer-index
                    my/zmk--selected my/zmk--swap-source col-px (my/zmk--dark-theme-p))))
    (my/zmk--cached-strip
     key
     (lambda ()
       (my/zmk--build-inspector-svg
        (my/zmk--current-layer) my/zmk--selected my/zmk--swap-source scale)))))

(defun my/zmk--set-strip-image (strip-key img)
  "Update the displayed image at STRIP-KEY in place without erasing the buffer."
  (when-let* ((pos (and my/zmk--svg-strip-pos (gethash strip-key my/zmk--svg-strip-pos))))
    (put-text-property pos (1+ pos) 'display img)))

(defun my/zmk--svg-rebuild-buffer ()
  "Insert the 4-row column-sliced SVG skeleton into the current buffer."
  (let* ((layout (my/zmk--svg-layout-metrics))
         (scale (nth 0 layout))
         (col-px (nth 1 layout))
         (left-pad (nth 2 layout))
         (dark (my/zmk--dark-theme-p))
         (pad-str (propertize " " 'display (list 'space :width (list left-pad)))))
    (setq my/zmk--svg-layout layout
          my/zmk--svg-strip-pos (make-hash-table :test 'equal)
          header-line-format nil)
    (erase-buffer)
    (cl-flet ((put-strip (skey kind id img)
                (let ((p (point)))
                  (insert (propertize " "
                                      'display img
                                      'my/zmk-strip-kind kind
                                      'my/zmk-strip-id id))
                  (puthash skey p my/zmk--svg-strip-pos))))
      ;; Row 1: Header tabs
      (insert pad-str)
      (put-strip 'header 'header 0 (my/zmk--header-image))
      (insert "\n")
      ;; Row 2: Split Sofle plates (left cap + cols 0..6 + inner cap + gap + inner cap + cols 7..13 + right cap)
      (insert pad-str)
      (put-strip 'cap-ll 'cap 'll
                 (my/zmk--cached-strip (list 'cap 'll col-px dark)
                                       (lambda () (my/zmk--build-plate-cap-svg 'll scale))))
      (dotimes (col 7)
        (put-strip (list 'col col) 'col col (my/zmk--col-image col)))
      (put-strip 'cap-lr 'cap 'lr
                 (my/zmk--cached-strip (list 'cap 'lr col-px dark)
                                       (lambda () (my/zmk--build-plate-cap-svg 'lr scale))))
      (put-strip 'cap-gap 'cap 'gap
                 (my/zmk--cached-strip (list 'cap 'gap col-px dark)
                                       (lambda () (my/zmk--build-plate-cap-svg 'gap scale))))
      (put-strip 'cap-rl 'cap 'rl
                 (my/zmk--cached-strip (list 'cap 'rl col-px dark)
                                       (lambda () (my/zmk--build-plate-cap-svg 'rl scale))))
      (cl-loop for col from 7 below 14 do
               (put-strip (list 'col col) 'col col (my/zmk--col-image col)))
      (put-strip 'cap-rr 'cap 'rr
                 (my/zmk--cached-strip (list 'cap 'rr col-px dark)
                                       (lambda () (my/zmk--build-plate-cap-svg 'rr scale))))
      (insert "\n")
      ;; Row 3: Encoder twist cards
      (insert pad-str)
      (put-strip 'enc-60 'enc 60 (my/zmk--enc-image 60))
      (put-strip 'enc-gap 'cap 'enc-gap
                 (my/zmk--cached-strip (list 'cap 'enc-gap col-px dark)
                                       (lambda () (my/zmk--build-enc-gap-svg scale))))
      (put-strip 'enc-61 'enc 61 (my/zmk--enc-image 61))
      (insert "\n")
      ;; Row 4: Inspector bar
      (insert pad-str)
      (put-strip 'inspector 'inspector 0 (my/zmk--inspector-image)))
    (setq my/zmk--svg-rendered-layer my/zmk--layer-index
          my/zmk--svg-rendered-sel my/zmk--selected
          my/zmk--svg-rendered-swap my/zmk--swap-source
          my/zmk--svg-rendered-mod my/zmk--modified
          my/zmk--svg-rendered-rev my/zmk--edit-rev)
    (goto-char (point-min))))

(defun my/zmk--render-svg (&optional force-rebuild)
  "Incrementally update only the changed SVG strips for instant responsiveness."
  (if (or force-rebuild
          (null my/zmk--svg-strip-pos)
          (null my/zmk--svg-layout)
          (= (buffer-size) 0))
      (my/zmk--svg-rebuild-buffer)
    (let* ((layer-changed (not (eql my/zmk--layer-index my/zmk--svg-rendered-layer)))
           (rev-changed (not (eql my/zmk--edit-rev my/zmk--svg-rendered-rev)))
           (mod-changed (not (eq my/zmk--modified my/zmk--svg-rendered-mod)))
           (sel-changed (not (eql my/zmk--selected my/zmk--svg-rendered-sel)))
           (swap-changed (not (equal my/zmk--swap-source my/zmk--svg-rendered-swap))))
      ;; Header only changes on layer switch, rename/edit, or modified flag toggle.
      (when (or layer-changed rev-changed mod-changed)
        (my/zmk--set-strip-image 'header (my/zmk--header-image)))
      ;; Columns: update all 14 on layer/edit change, or ONLY the 1-2 touched cols on move!
      (if (or layer-changed rev-changed)
          (dotimes (col 14)
            (my/zmk--set-strip-image (list 'col col) (my/zmk--col-image col)))
        (let ((dirty-cols nil))
          (when sel-changed
            (when-let* ((c (my/zmk--col-of-slot my/zmk--svg-rendered-sel)))
              (cl-pushnew c dirty-cols))
            (when-let* ((c (my/zmk--col-of-slot my/zmk--selected)))
              (cl-pushnew c dirty-cols)))
          (when swap-changed
            (when-let* ((s (my/zmk--swap-slot-in-layer my/zmk--layer-index my/zmk--svg-rendered-swap))
                        (c (my/zmk--col-of-slot s)))
              (cl-pushnew c dirty-cols))
            (when-let* ((s (my/zmk--swap-slot-in-layer my/zmk--layer-index my/zmk--swap-source))
                        (c (my/zmk--col-of-slot s)))
              (cl-pushnew c dirty-cols)))
          (dolist (col dirty-cols)
            (my/zmk--set-strip-image (list 'col col) (my/zmk--col-image col)))))
      ;; Encoders: update on layer/edit change or when selection enters/leaves slot 60/61.
      (dolist (eslot '(60 61))
        (when (or layer-changed rev-changed
                  (and sel-changed
                       (or (eql my/zmk--svg-rendered-sel eslot)
                           (eql my/zmk--selected eslot))))
          (my/zmk--set-strip-image (if (= eslot 60) 'enc-60 'enc-61)
                                   (my/zmk--enc-image eslot))))
      ;; Inspector: small 2-line strip.
      (when (or layer-changed rev-changed sel-changed swap-changed)
        (my/zmk--set-strip-image 'inspector (my/zmk--inspector-image)))
      (setq my/zmk--svg-rendered-layer my/zmk--layer-index
            my/zmk--svg-rendered-sel my/zmk--selected
            my/zmk--svg-rendered-swap my/zmk--swap-source
            my/zmk--svg-rendered-mod my/zmk--modified
            my/zmk--svg-rendered-rev my/zmk--edit-rev))))

(defun my/zmk--svg-enabled-p ()
  "Return non-nil if the buffer should render using vector SVG."
  (and my/zmk-keymap-use-svg
       (display-graphic-p)
       (fboundp 'image-type-available-p)
       (image-type-available-p 'svg)))

;;; Fixed-Width Text Renderer (Terminal / Batch Fallback)

(defun my/zmk--header-line ()
  "Build the header line with layer tabs for text fallback mode."
  (let* ((layers (my/zmk-document-layers my/zmk--doc))
         (tabs
          (cl-loop for l in layers
                   for i from 0
                   collect
                   (propertize
                    (format " %d:%s " i (my/zmk-layer-display-name l))
                    'face (if (= i my/zmk--layer-index)
                              'my/zmk-keymap-tab-active
                            'my/zmk-keymap-tab-inactive))))
         (mod-flag (if my/zmk--modified (propertize " [modified]" 'face 'warning) "")))
    (concat "  Sofle  " (string-join tabs " ") mod-flag)))

(defun my/zmk--insert-keycap-row (layer row-vec)
  "Insert 4 lines rendering ROW-VEC of Sofle keycaps for LAYER."
  (let* ((w my/zmk-keymap-cell-inner)
         (horiz (make-string w ?─))
         (blank (make-string (+ w 2) ?\s))
         (gap "    ")
         (top-line nil) (mid1-line nil) (mid2-line nil) (bot-line nil))
    (cl-loop for col from 0 below 14
             for slot = (aref row-vec col)
             do
             (when (= col 7)
               (push gap top-line) (push gap mid1-line)
               (push gap mid2-line) (push gap bot-line))
             (if (null slot)
                 (progn
                   (push blank top-line) (push blank mid1-line)
                   (push blank mid2-line) (push blank bot-line))
               (let* ((binding (my/zmk--slot-binding layer slot))
                      (info (my/zmk--format-keycap-lines my/zmk--doc binding))
                      (selected (eql slot my/zmk--selected))
                      (swap-src (and my/zmk--swap-source
                                     (eql (car my/zmk--swap-source) my/zmk--layer-index)
                                     (eql (cdr my/zmk--swap-source) slot)))
                      (bface (cond (selected 'my/zmk-keymap-selected-border)
                                   (swap-src 'my/zmk-keymap-swap-border)
                                   (t 'my/zmk-keymap-border)))
                      (tface (if selected 'my/zmk-keymap-selected-body (plist-get info :face)))
                      (sface (if selected 'my/zmk-keymap-selected-body 'my/zmk-keymap-sublabel))
                      (props (list 'my/zmk-slot slot))
                      (tl (if selected "┏" "╭")) (tr (if selected "┓" "╮"))
                      (bl (if selected "┗" "╰")) (br (if selected "┛" "╯"))
                      (vl (if selected "┃" "│"))
                      (hz (if selected (make-string w ?━) horiz)))
                 (push (apply #'propertize (concat tl hz tr) 'face bface props) top-line)
                 (push (concat (apply #'propertize vl 'face bface props)
                               (apply #'propertize (my/zmk--fit-center (plist-get info :top) w)
                                      'face tface props)
                               (apply #'propertize vl 'face bface props))
                       mid1-line)
                 (push (concat (apply #'propertize vl 'face bface props)
                               (apply #'propertize (my/zmk--fit-center (plist-get info :bot) w)
                                      'face sface props)
                               (apply #'propertize vl 'face bface props))
                       mid2-line)
                 (push (apply #'propertize (concat bl hz br) 'face bface props) bot-line))))
    (let ((indent "  "))
      (insert indent (apply #'concat (nreverse top-line)) "\n")
      (insert indent (apply #'concat (nreverse mid1-line)) "\n")
      (insert indent (apply #'concat (nreverse mid2-line)) "\n")
      (insert indent (apply #'concat (nreverse bot-line)) "\n"))))

(defun my/zmk--render-text ()
  "Render fixed-width text Sofle layout into the current buffer."
  (let ((layer (my/zmk--current-layer)))
    (setq header-line-format (my/zmk--header-line)
          my/zmk--svg-strip-pos nil)
    (erase-buffer)
    (insert "\n")
    (dolist (row-vec my/zmk-keymap-sofle-grid)
      (my/zmk--insert-keycap-row layer row-vec))
    (let* ((s0 (or (nth 0 (my/zmk-layer-sensors layer)) "(none)"))
           (s1 (or (nth 1 (my/zmk-layer-sensors layer)) "(none)"))
           (binding (or (my/zmk--slot-binding layer my/zmk--selected) "(none)")))
      (insert (format "\n  Left Encoder : %s\n  Right Encoder: %s\n" s0 s1))
      (insert (format "\n  Selected #%d  %s\n" my/zmk--selected binding)))
    (goto-char (point-min))))

(defun my/zmk--render (&optional force-rebuild)
  "Redraw the visual Sofle buffer from `my/zmk--doc'."
  (let ((inhibit-read-only t))
    (if (my/zmk--svg-enabled-p)
        (my/zmk--render-svg force-rebuild)
      (my/zmk--render-text))))

(defun my/zmk-keymap-toggle-svg ()
  "Toggle between vector SVG and fixed-width text rendering."
  (interactive)
  (setq my/zmk-keymap-use-svg (not my/zmk-keymap-use-svg))
  (my/zmk--render t))

;;; Spatial Movement & Exact Strip Mouse Hit-Testing

(defun my/zmk--grid-coords-for-slot (slot)
  "Return (ROW . COL) for SLOT (0..61) in the Sofle visual layout."
  (cond
   ((= slot 60) '(5 . 3))
   ((= slot 61) '(5 . 10))
   (t
    (cl-loop for row-vec in my/zmk-keymap-sofle-grid
             for r from 0
             thereis (cl-loop for col from 0 below (length row-vec)
                              when (eql (aref row-vec col) slot)
                              return (cons r col))))))

(defun my/zmk--slot-at-grid-coords (row col)
  "Return slot index at visual ROW (0..5) and COL (0..13), or nil."
  (cond
   ((= row 5) (if (< col 7) 60 61))
   ((and (>= row 0) (< row 5) (>= col 0) (< col 14))
    (aref (nth row my/zmk-keymap-sofle-grid) col))
   (t nil)))

(defun my/zmk--move (dr dc)
  "Move selected keycap by DR rows and DC columns in the Sofle grid."
  (let* ((coords (my/zmk--grid-coords-for-slot my/zmk--selected))
         (r (car coords))
         (c (cdr coords)))
    (cond
     ((/= dc 0)
      (if (= r 5)
          (setq my/zmk--selected (if (> dc 0) 61 60))
        (let ((nc (+ c dc))
              (found nil))
          (while (and (>= nc 0) (< nc 14) (not found))
            (setq found (my/zmk--slot-at-grid-coords r nc)
                  nc (+ nc dc)))
          (when found
            (setq my/zmk--selected found)))))
     ((/= dr 0)
      (let ((nr (+ r dr))
            (found nil))
        (while (and (>= nr 0) (<= nr 5) (not found))
          (setq found (my/zmk--slot-at-grid-coords nr c))
          (unless found
            (cl-loop for delta from 1 to 13
                     for left = (- c delta)
                     for right = (+ c delta)
                     when (and (>= left 0) (my/zmk--slot-at-grid-coords nr left))
                     do (setq found (my/zmk--slot-at-grid-coords nr left)) and return nil
                     when (and (< right 14) (my/zmk--slot-at-grid-coords nr right))
                     do (setq found (my/zmk--slot-at-grid-coords nr right)) and return nil))
          (setq nr (+ nr dr)))
        (when found
          (setq my/zmk--selected found)))))
    ;; Coalesce held-key repeats so navigation stays lag-free.
    (unless (input-pending-p)
      (my/zmk--render))))

(defun my/zmk-keymap-left ()  "Move left one key."  (interactive) (my/zmk--move 0 -1))
(defun my/zmk-keymap-right () "Move right one key." (interactive) (my/zmk--move 0 1))
(defun my/zmk-keymap-up ()    "Move up one row."    (interactive) (my/zmk--move -1 0))
(defun my/zmk-keymap-down ()  "Move down one row."  (interactive) (my/zmk--move 1 0))

(defun my/zmk-keymap-row-start ()
  "Jump to the leftmost key on the current row."
  (interactive)
  (let* ((r (car (my/zmk--grid-coords-for-slot my/zmk--selected))))
    (setq my/zmk--selected
          (if (= r 5) 60
            (cl-loop for col from 0 below 14
                     thereis (my/zmk--slot-at-grid-coords r col))))
    (my/zmk--render)))

(defun my/zmk-keymap-row-end ()
  "Jump to the rightmost key on the current row."
  (interactive)
  (let* ((r (car (my/zmk--grid-coords-for-slot my/zmk--selected))))
    (setq my/zmk--selected
          (if (= r 5) 61
            (cl-loop for col from 13 downto 0
                     thereis (my/zmk--slot-at-grid-coords r col))))
    (my/zmk--render)))

(defun my/zmk--svg-hit-at-event (event)
  "Return `(KIND . ID)' for mouse EVENT over one of the SVG strip images."
  (let* ((posn (event-start event))
         (pt (posn-point posn))
         (kind (and pt (get-text-property pt 'my/zmk-strip-kind)))
         (id (and pt (get-text-property pt 'my/zmk-strip-id)))
         (xy (posn-object-x-y posn))
         (wh (posn-object-width-height posn)))
    (pcase kind
      ('enc (cons 'slot id))
      ('header
       (when (and xy wh (> (car wh) 0))
         (let ((vx (* (/ (float (car xy)) (float (car wh))) my/zmk-svg-board-w)))
           (when-let* ((tab (cl-find-if (lambda (tb)
                                          (and (>= vx (nth 1 tb)) (<= vx (nth 2 tb))))
                                        my/zmk--svg-tab-hitboxes)))
             (cons 'layer (nth 0 tab))))))
      ('col
       (when (and xy wh (> (cdr wh) 0))
         (let ((vy (* (/ (float (cdr xy)) (float (cdr wh))) my/zmk-svg-plate-h)))
           (cl-loop for row from 0 below 5
                    for slot = (aref (nth row my/zmk-keymap-sofle-grid) id)
                    when slot
                    do (let* ((geom (my/zmk--col-key-geom row id))
                              (y0 (car geom))
                              (y1 (+ y0 (cdr geom))))
                         (when (and (>= vy (- y0 2)) (<= vy (+ y1 4)))
                           (cl-return (cons 'slot slot))))))))
      (_ nil))))

(defun my/zmk-keymap-mouse-select (event)
  "Select the keycap, encoder, or layer tab clicked by mouse EVENT."
  (interactive "e")
  (if-let* ((hit (my/zmk--svg-hit-at-event event)))
      (pcase (car hit)
        ('layer (my/zmk-keymap-select-layer (cdr hit)))
        ('slot (setq my/zmk--selected (cdr hit))
               (my/zmk--render)))
    (let ((pos (posn-point (event-start event))))
      (when-let* ((slot (and pos (get-text-property pos 'my/zmk-slot))))
        (setq my/zmk--selected slot)
        (my/zmk--render)))))

(defun my/zmk-keymap-mouse-edit (event)
  "Select and edit the keycap double-clicked by mouse EVENT."
  (interactive "e")
  (let ((hit (my/zmk--svg-hit-at-event event)))
    (my/zmk-keymap-mouse-select event)
    (when (or (null hit) (eq (car hit) 'slot))
      (my/zmk-keymap-edit))))

;;; Layer Navigation

(defun my/zmk-keymap-select-layer (index)
  "Switch active layer to INDEX."
  (interactive "nLayer index: ")
  (let ((count (length (my/zmk-document-layers my/zmk--doc))))
    (when (and (>= index 0) (< index count))
      (setq my/zmk--layer-index index)
      (my/zmk--render))))

(defun my/zmk-keymap-next-layer ()
  "Switch to the next layer."
  (interactive)
  (let ((count (length (my/zmk-document-layers my/zmk--doc))))
    (setq my/zmk--layer-index (mod (1+ my/zmk--layer-index) count))
    (my/zmk--render)))

(defun my/zmk-keymap-prev-layer ()
  "Switch to the previous layer."
  (interactive)
  (let ((count (length (my/zmk-document-layers my/zmk--doc))))
    (setq my/zmk--layer-index (mod (1- my/zmk--layer-index) count))
    (my/zmk--render)))

;;; Interactive Pickers & Editing

(defun my/zmk--annotated-read (prompt alist &optional initial require-match)
  "Prompt with PROMPT over ALIST ((KEY . DESCRIPTION) ...) showing annotations."
  (let* ((completion-extra-properties
          (list :annotation-function
                (lambda (cand)
                  (when-let* ((desc (cdr (assoc cand alist))))
                    (format "  - %s" desc))))))
    (completing-read prompt (mapcar #'car alist) nil require-match initial)))

(defun my/zmk--pick-keycode (prompt &optional allow-mod-wrap)
  "Prompt for a ZMK keycode with descriptions.
When ALLOW-MOD-WRAP is non-nil, optionally wrap with modifier macros."
  (let* ((code (my/zmk--annotated-read prompt my/zmk-keymap-keycodes nil nil)))
    (if (and allow-mod-wrap (not (string-match-p "(" code)))
        (let* ((choice (completing-read
                        (format "Wrap %s with modifiers? " code)
                        (mapcar #'car my/zmk-keymap-modifier-wrappers)
                        nil t nil nil "None"))
               (wrap (cdr (assoc choice my/zmk-keymap-modifier-wrappers))))
          (cond
           ((null wrap) code)
           ((string-match-p "(" wrap)
            (format "%s(%s))" wrap code))
           (t
            (format "%s(%s)" wrap code))))
      code)))

(defun my/zmk--pick-layer (prompt)
  "Prompt for a layer by index and display name, returning its numeric string."
  (let* ((alist (cl-loop for l in (my/zmk-document-layers my/zmk--doc)
                         for i from 0
                         collect (cons (number-to-string i)
                                       (my/zmk-layer-display-name l)))))
    (my/zmk--annotated-read prompt alist nil t)))

(defun my/zmk--all-behaviors ()
  "Return combined alist of built-in and file-defined custom behaviors."
  (append my/zmk-keymap-behaviors
          (mapcar (lambda (c)
                    (cons (car c) (list (nth 0 (cdr c)) (nth 1 (cdr c)))))
                  (my/zmk-document-custom-behaviors my/zmk--doc))
          '(("raw" . ("Enter raw ZMK binding string" 0)))))

(defconst my/zmk-keymap-scroll-presets
  '(("SCRL_UP SCRL_DOWN"     . "Vertical scroll (CW up, CCW down)")
    ("SCRL_DOWN SCRL_UP"     . "Vertical scroll reversed (CW down, CCW up)")
    ("SCRL_LEFT SCRL_RIGHT"  . "Horizontal scroll (CW left, CCW right)")
    ("SCRL_RIGHT SCRL_LEFT"  . "Horizontal scroll reversed (CW right, CCW left)"))
  "Presets for `&scroll_encoder' bindings.")

(defun my/zmk--prompt-encoder-binding (current)
  "Prompt for a rotary encoder binding (`&scroll_encoder', `&inc_dec_kp', or flip)."
  (let* ((choices
          '(("swap"            . "Flip CW / CCW direction of current binding")
            ("&scroll_encoder" . "Mouse wheel scroll (works on macOS + Mos)")
            ("&inc_dec_kp"     . "Key press on rotate (Volume, Brightness, PgUp/Dn)")
            ("raw"             . "Enter raw ZMK sensor binding")))
         (kind (my/zmk--annotated-read
                (format "Encoder action (current: %s): " (or current "none"))
                choices nil t)))
    (pcase kind
      ("swap"
       (let ((p (split-string (string-trim (or current "")))))
         (if (= (length p) 3)
             (format "%s %s %s" (nth 0 p) (nth 2 p) (nth 1 p))
           (user-error "Current encoder binding cannot be flipped: %s" current))))
      ("&scroll_encoder"
       (let ((preset (my/zmk--annotated-read
                      "Scroll direction: " my/zmk-keymap-scroll-presets nil nil)))
         (unless (string-empty-p preset)
           (format "&scroll_encoder %s" preset))))
      ("&inc_dec_kp"
       (let* ((cw  (my/zmk--pick-keycode "Encoder CW (1st / inc) keycode: " nil))
              (ccw (my/zmk--pick-keycode "Encoder CCW (2nd / dec) keycode: " nil)))
         (if (and (not (string-empty-p cw)) (not (string-empty-p ccw)))
             (format "&inc_dec_kp %s %s" cw ccw)
           current)))
      ("raw"
       (read-string "Raw ZMK sensor binding: " (or current "")))
      (_ current))))

(defun my/zmk--prompt-key-binding (current)
  "Prompt interactively for a ZMK key binding, defaulting from CURRENT."
  (let* ((all (my/zmk--all-behaviors))
         (beh-alist (mapcar (lambda (entry) (cons (car entry) (nth 0 (cdr entry)))) all))
         (beh (my/zmk--annotated-read
               (format "Behavior (current: %s): " (or current "&none"))
               beh-alist nil t))
         (spec (cdr (assoc beh all))))
    (cond
     ((string= beh "raw")
      (read-string "Raw ZMK binding: " (or current "")))
     ((= (nth 1 spec) 0)
      beh)
     (t
      (let* ((arg-types (nthcdr 2 spec))
             (args
              (if arg-types
                  (mapcar
                   (lambda (atype)
                     (pcase atype
                       ('key (my/zmk--pick-keycode
                              (format "%s keycode: " beh)
                              (string= beh "&kp")))
                       ('mod (my/zmk--annotated-read
                              (format "%s hold modifier: " beh)
                              my/zmk-keymap-modifier-keys nil nil))
                       ('layer (my/zmk--pick-layer (format "%s layer: " beh)))
                       ('bt (my/zmk--annotated-read "&bt action: " my/zmk-keymap-bt-args nil nil))
                       ('out (my/zmk--annotated-read "&out action: " my/zmk-keymap-out-args nil nil))
                       ('rgb (my/zmk--annotated-read "&rgb_ug action: " my/zmk-keymap-rgb-args nil nil))
                       ('ext-power (my/zmk--annotated-read "&ext_power action: " my/zmk-keymap-ext-power-args nil nil))
                       (_ (read-string (format "%s arg: " beh)))))
                   arg-types)
                (cl-loop for i from 1 to (nth 1 spec)
                         collect (read-string (format "%s arg %d: " beh i))))))
        (string-join (cons beh args) " "))))))

(defun my/zmk-keymap-edit ()
  "Edit the binding at the selected keycap or encoder, or complete a swap."
  (interactive)
  (if my/zmk--swap-source
      (my/zmk-keymap-swap)
    (let* ((layer (my/zmk--current-layer))
           (cur (my/zmk--slot-binding layer my/zmk--selected))
           (new-val (if (>= my/zmk--selected 60)
                        (my/zmk--prompt-encoder-binding cur)
                      (my/zmk--prompt-key-binding cur))))
      (when (and new-val (not (string-empty-p (string-trim new-val))))
        (my/zmk--push-undo)
        (my/zmk--set-slot-binding layer my/zmk--selected (string-trim new-val))
        (my/zmk--render)))))

(defun my/zmk-keymap-edit-raw ()
  "Edit the raw ZMK binding string at the selected slot."
  (interactive)
  (let* ((layer (my/zmk--current-layer))
         (cur (or (my/zmk--slot-binding layer my/zmk--selected) ""))
         (new-val (string-trim (read-string "ZMK binding: " cur))))
    (unless (string-empty-p new-val)
      (my/zmk--push-undo)
      (my/zmk--set-slot-binding layer my/zmk--selected new-val)
      (my/zmk--render))))

(defun my/zmk-keymap-set-trans ()
  "Set the selected key to `&trans'."
  (interactive)
  (when (< my/zmk--selected 60)
    (my/zmk--push-undo)
    (my/zmk--set-slot-binding (my/zmk--current-layer) my/zmk--selected "&trans")
    (my/zmk--render)))

(defun my/zmk-keymap-set-none ()
  "Set the selected key to `&none'."
  (interactive)
  (when (< my/zmk--selected 60)
    (my/zmk--push-undo)
    (my/zmk--set-slot-binding (my/zmk--current-layer) my/zmk--selected "&none")
    (my/zmk--render)))

(defun my/zmk-keymap-yank ()
  "Copy the binding at the selected slot."
  (interactive)
  (let ((val (my/zmk--slot-binding (my/zmk--current-layer) my/zmk--selected)))
    (setq my/zmk--yank-ring val)
    (kill-new (or val ""))
    (message "Yanked: %s" val)))

(defun my/zmk-keymap-paste ()
  "Paste the previously yanked binding onto the selected slot."
  (interactive)
  (unless my/zmk--yank-ring
    (user-error "Nothing yanked yet"))
  (my/zmk--push-undo)
  (my/zmk--set-slot-binding (my/zmk--current-layer) my/zmk--selected my/zmk--yank-ring)
  (my/zmk--render)
  (message "Pasted: %s" my/zmk--yank-ring))

(defun my/zmk-keymap-swap ()
  "Mark source key for swap, or complete swap with the selected key."
  (interactive)
  (when (>= my/zmk--selected 60)
    (user-error "Swap works on key positions (0-59)"))
  (if (null my/zmk--swap-source)
      (progn
        (setq my/zmk--swap-source (cons my/zmk--layer-index my/zmk--selected))
        (my/zmk--render))
    (let* ((src-layer-idx (car my/zmk--swap-source))
           (src-slot (cdr my/zmk--swap-source))
           (dst-layer-idx my/zmk--layer-index)
           (dst-slot my/zmk--selected)
           (src-layer (nth src-layer-idx (my/zmk-document-layers my/zmk--doc)))
           (dst-layer (nth dst-layer-idx (my/zmk-document-layers my/zmk--doc))))
      (setq my/zmk--swap-source nil)
      (unless (and (= src-layer-idx dst-layer-idx) (= src-slot dst-slot))
        (my/zmk--push-undo)
        (let ((a (my/zmk--slot-binding src-layer src-slot))
              (b (my/zmk--slot-binding dst-layer dst-slot)))
          (my/zmk--set-slot-binding src-layer src-slot b)
          (my/zmk--set-slot-binding dst-layer dst-slot a)
          (message "Swapped %s <-> %s" a b)))
      (my/zmk--render))))

(defun my/zmk-keymap-cancel ()
  "Cancel an active swap selection."
  (interactive)
  (when my/zmk--swap-source
    (setq my/zmk--swap-source nil)
    (my/zmk--render)
    (message "Swap cancelled")))

(defun my/zmk-keymap-undo ()
  "Undo the last edit in the visual keymap editor."
  (interactive)
  (unless my/zmk--undo-stack
    (user-error "Nothing to undo"))
  (push (my/zmk--snapshot-state) my/zmk--redo-stack)
  (my/zmk--restore-snapshot (pop my/zmk--undo-stack)))

(defun my/zmk-keymap-redo ()
  "Redo the last undone edit in the visual keymap editor."
  (interactive)
  (unless my/zmk--redo-stack
    (user-error "Nothing to redo"))
  (push (my/zmk--snapshot-state) my/zmk--undo-stack)
  (my/zmk--restore-snapshot (pop my/zmk--redo-stack)))

;;; Layer Management

(defun my/zmk-keymap-rename-layer ()
  "Rename the current layer's `display-name'."
  (interactive)
  (let* ((layer (my/zmk--current-layer))
         (new-name (string-trim
                    (read-string "Layer display name: "
                                 (my/zmk-layer-display-name layer)))))
    (unless (string-empty-p new-name)
      (my/zmk--push-undo)
      (setf (my/zmk-layer-display-name layer) new-name
            (my/zmk-layer-dirty layer) t)
      (setq my/zmk--modified t
            my/zmk--edit-rev (1+ my/zmk--edit-rev))
      (my/zmk--render))))

(defun my/zmk-keymap-add-layer (&optional copy-current)
  "Add a new layer (transparent, or copied when COPY-CURRENT is non-nil)."
  (interactive "P")
  (let* ((name (string-trim (read-string "New layer name: ")))
         (node (replace-regexp-in-string "[^a-zA-Z0-9_]" "_" (downcase name))))
    (when (string-empty-p name)
      (user-error "Layer name cannot be empty"))
    (unless (string-suffix-p "_layer" node)
      (setq node (concat node "_layer")))
    (my/zmk--push-undo)
    (let* ((cur (my/zmk--current-layer))
           (new-layer
            (my/zmk-layer-create
             :node-name node
             :display-name name
             :bindings (if copy-current
                           (copy-sequence (my/zmk-layer-bindings cur))
                         (make-list 60 "&trans"))
             :sensors (when copy-current
                        (copy-sequence (my/zmk-layer-sensors cur)))
             :dirty t)))
      (setf (my/zmk-document-layers my/zmk--doc)
            (append (my/zmk-document-layers my/zmk--doc) (list new-layer)))
      (setq my/zmk--layer-index (1- (length (my/zmk-document-layers my/zmk--doc)))
            my/zmk--modified t
            my/zmk--edit-rev (1+ my/zmk--edit-rev))
      (my/zmk--render))))

(defun my/zmk-keymap-duplicate-layer ()
  "Duplicate the current layer."
  (interactive)
  (my/zmk-keymap-add-layer t))

;;; Save, Reload, Raw Source & Local Build

(defun my/zmk-keymap-save ()
  "Write edits surgically back to the `.keymap' file and re-parse."
  (interactive)
  (let* ((file (my/zmk-document-file my/zmk--doc))
         (text (my/zmk-serialize-document my/zmk--doc)))
    (with-temp-file file
      (insert text))
    (setq my/zmk--doc (my/zmk-parse-file file)
          my/zmk--modified nil
          my/zmk--edit-rev (1+ my/zmk--edit-rev))
    (when-let* ((raw-buf (find-buffer-visiting file)))
      (with-current-buffer raw-buf
        (unless (buffer-modified-p)
          (revert-buffer t t t))))
    (my/zmk--render)
    (message "Saved %s" (abbreviate-file-name file))))

(defun my/zmk-keymap-revert ()
  "Reload the `.keymap' file from disk."
  (interactive)
  (when (or (not my/zmk--modified)
            (yes-or-no-p "Discard unsaved keymap edits and reload? "))
    (setq my/zmk--doc (my/zmk-parse-file (my/zmk-document-file my/zmk--doc))
          my/zmk--modified nil
          my/zmk--undo-stack nil
          my/zmk--redo-stack nil
          my/zmk--swap-source nil
          my/zmk--edit-rev (1+ my/zmk--edit-rev))
    (when my/zmk--svg-cache (clrhash my/zmk--svg-cache))
    (my/zmk--render t)
    (message "Reloaded %s" (abbreviate-file-name (my/zmk-document-file my/zmk--doc)))))

(defun my/zmk-keymap-open-raw ()
  "Open the underlying `.keymap' file in another window at the active layer."
  (interactive)
  (let ((file (my/zmk-document-file my/zmk--doc))
        (layer (my/zmk--current-layer)))
    (find-file-other-window file)
    (when-let* ((pos (my/zmk-layer-node-start layer)))
      (goto-char (1+ pos))
      (recenter))))

(defun my/zmk--run-build-script (&rest args)
  "Run `my/zmk-keymap-build-script' with ARGS in a `compilation-mode' buffer."
  (when (and my/zmk--modified
             (yes-or-no-p "Save keymap changes before building? "))
    (my/zmk-keymap-save))
  (let* ((default-directory (file-name-as-directory
                             (expand-file-name my/zmk-keymap-repo-dir)))
         (script (expand-file-name my/zmk-keymap-build-script default-directory)))
    (unless (file-executable-p script)
      (user-error "Build script not found or not executable: %s" script))
    (compile (mapconcat #'shell-quote-argument (cons script args) " "))))

(defun my/zmk-keymap-build-both ()
  "Build both `sofle_left' and `sofle_right' firmware locally via Colima."
  (interactive)
  (my/zmk--run-build-script "both"))

(defun my/zmk-keymap-build-left ()
  "Build `sofle_left' firmware locally."
  (interactive)
  (my/zmk--run-build-script "left"))

(defun my/zmk-keymap-build-right ()
  "Build `sofle_right' firmware locally."
  (interactive)
  (my/zmk--run-build-script "right"))

(defun my/zmk-keymap-build-reset ()
  "Build `settings_reset' firmware locally."
  (interactive)
  (my/zmk--run-build-script "reset"))

(defun my/zmk--latest-build-label ()
  "Return a short label for the latest local build in `firmware/manifest.json'."
  (let ((file (expand-file-name "firmware/manifest.json" my/zmk-keymap-repo-dir)))
    (when (file-readable-p file)
      (condition-case nil
          (let* ((json-object-type 'alist)
                 (json-key-type 'string)
                 (m (json-read-file file))
                 (note (cdr (assoc "note" m)))
                 (built (cdr (assoc "built_at" m))))
            (when (or note built)
              (format "Last build: %s%s"
                      (or note "firmware")
                      (if (and built (>= (length built) 16))
                          (format " (%s)" (substring built 5 16))
                        ""))))
        (error nil)))))

(defun my/zmk-keymap-build-and-publish ()
  "Prompt for an optional note, build both halves, and publish to GitHub Releases."
  (interactive)
  (let ((note (string-trim (read-string "Build note (shown in phone app, optional): "))))
    (if (string-empty-p note)
        (my/zmk--run-build-script "both" "--publish")
      (my/zmk--run-build-script "both" "--publish" "--note" note))))

(defun my/zmk-keymap-publish-only ()
  "Publish the latest locally built `.uf2' files to GitHub Releases."
  (interactive)
  (let ((note (string-trim (read-string "Build note (optional, RET keeps current): "))))
    (if (string-empty-p note)
        (my/zmk--run-build-script "--publish-only")
      (my/zmk--run-build-script "--publish-only" "--note" note))))

(defun my/zmk-keymap-clean-build ()
  "Run a clean pristine build of both halves."
  (interactive)
  (my/zmk--run-build-script "both" "--clean"))

(defun my/zmk-keymap-update-zmk ()
  "Run `west update' and rebuild both halves."
  (interactive)
  (my/zmk--run-build-script "both" "--update"))

(defun my/zmk-keymap-magit ()
  "Open Magit status in `my/zmk-keymap-repo-dir'."
  (interactive)
  (if (fboundp 'magit-status)
      (magit-status my/zmk-keymap-repo-dir)
    (dired my/zmk-keymap-repo-dir)))

(defun my/zmk-keymap-quit ()
  "Close the visual keymap editor buffer."
  (interactive)
  (when (or (not my/zmk--modified)
            (yes-or-no-p "Unsaved keymap edits will be lost. Quit anyway? "))
    (quit-window t)))

;;; Transient Hub

(transient-define-prefix my/zmk-keymap-dispatch ()
  "ZMK Sofle keymap editor commands."
  [["Edit"
    ("RET" "Edit key / encoder"  my/zmk-keymap-edit)
    ("R"   "Edit raw binding"    my/zmk-keymap-edit-raw)
    ("s"   "Swap keys"           my/zmk-keymap-swap)
    ("y"   "Yank binding"        my/zmk-keymap-yank)
    ("p"   "Paste binding"       my/zmk-keymap-paste)
    ("t"   "Set &trans"          my/zmk-keymap-set-trans)
    ("x"   "Set &none"           my/zmk-keymap-set-none)]
   ["Layers & File"
    ("n"   "Rename layer"        my/zmk-keymap-rename-layer)
    ("a"   "Add blank layer"     my/zmk-keymap-add-layer)
    ("D"   "Duplicate layer"     my/zmk-keymap-duplicate-layer)
    ("w"   "Save .keymap"        my/zmk-keymap-save)
    ("r"   "Reload from disk"    my/zmk-keymap-revert)
    ("o"   "Open raw .keymap"    my/zmk-keymap-open-raw)
    ("v"   "Toggle SVG / text"   my/zmk-keymap-toggle-svg)
    ("g"   "Magit status"        my/zmk-keymap-magit)]
   ["Build & Phone Sync"
    ("b"   "Build both halves"   my/zmk-keymap-build-both)
    ("l"   "Build left only"     my/zmk-keymap-build-left)
    ("i"   "Build right only"    my/zmk-keymap-build-right)
    ("P"   "Build + publish"     my/zmk-keymap-build-and-publish)
    ("u"   "Publish existing"    my/zmk-keymap-publish-only)
    ("C"   "Clean build"         my/zmk-keymap-clean-build)
    ("U"   "West update + build" my/zmk-keymap-update-zmk)
    ("X"   "Build reset UF2"     my/zmk-keymap-build-reset)]])

;;; Major Mode, Theme Sync & Evil Keybindings

(defvar my/zmk-keymap-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "h") #'my/zmk-keymap-left)
    (define-key map (kbd "j") #'my/zmk-keymap-down)
    (define-key map (kbd "k") #'my/zmk-keymap-up)
    (define-key map (kbd "l") #'my/zmk-keymap-right)
    (define-key map (kbd "<left>") #'my/zmk-keymap-left)
    (define-key map (kbd "<down>") #'my/zmk-keymap-down)
    (define-key map (kbd "<up>") #'my/zmk-keymap-up)
    (define-key map (kbd "<right>") #'my/zmk-keymap-right)
    (define-key map (kbd "0") #'my/zmk-keymap-row-start)
    (define-key map (kbd "^") #'my/zmk-keymap-row-start)
    (define-key map (kbd "$") #'my/zmk-keymap-row-end)
    (define-key map (kbd "H") #'my/zmk-keymap-prev-layer)
    (define-key map (kbd "L") #'my/zmk-keymap-next-layer)
    (define-key map (kbd "TAB") #'my/zmk-keymap-next-layer)
    (define-key map (kbd "<backtab>") #'my/zmk-keymap-prev-layer)
    (define-key map (kbd "RET") #'my/zmk-keymap-edit)
    (define-key map (kbd "c") #'my/zmk-keymap-edit)
    (define-key map (kbd "i") #'my/zmk-keymap-edit)
    (define-key map (kbd "R") #'my/zmk-keymap-edit-raw)
    (define-key map (kbd "y") #'my/zmk-keymap-yank)
    (define-key map (kbd "p") #'my/zmk-keymap-paste)
    (define-key map (kbd "s") #'my/zmk-keymap-swap)
    (define-key map (kbd "t") #'my/zmk-keymap-set-trans)
    (define-key map (kbd "x") #'my/zmk-keymap-set-none)
    (define-key map (kbd "u") #'my/zmk-keymap-undo)
    (define-key map (kbd "C-r") #'my/zmk-keymap-redo)
    (define-key map (kbd "w") #'my/zmk-keymap-save)
    (define-key map (kbd "C-x C-s") #'my/zmk-keymap-save)
    (define-key map (kbd "o") #'my/zmk-keymap-open-raw)
    (define-key map (kbd "v") #'my/zmk-keymap-toggle-svg)
    (define-key map (kbd "g") #'my/zmk-keymap-magit)
    (define-key map (kbd "b") #'my/zmk-keymap-build-both)
    (define-key map (kbd "P") #'my/zmk-keymap-build-and-publish)
    (define-key map (kbd "?") #'my/zmk-keymap-dispatch)
    (define-key map (kbd ",") #'my/zmk-keymap-dispatch)
    (define-key map (kbd "q") #'my/zmk-keymap-quit)
    (define-key map (kbd "<escape>") #'my/zmk-keymap-cancel)
    (define-key map [down-mouse-1] #'ignore)
    (define-key map [drag-mouse-1] #'ignore)
    (define-key map [mouse-1] #'my/zmk-keymap-mouse-select)
    (define-key map [double-mouse-1] #'my/zmk-keymap-mouse-edit)
    (dotimes (n 9)
      (let ((idx n))
        (define-key map (kbd (number-to-string (1+ n)))
          (lambda () (interactive) (my/zmk-keymap-select-layer idx)))))
    map)
  "Keymap for `my/zmk-keymap-mode'.")

(defun my/zmk--setup-evil-keys ()
  "Install Evil normal-state bindings for `my/zmk-keymap-mode'."
  (when (fboundp 'evil-set-initial-state)
    (evil-set-initial-state 'my/zmk-keymap-mode 'normal))
  (when (fboundp 'evil-define-key*)
    (evil-define-key* 'normal my/zmk-keymap-mode-map
      "h" #'my/zmk-keymap-left
      "j" #'my/zmk-keymap-down
      "k" #'my/zmk-keymap-up
      "l" #'my/zmk-keymap-right
      (kbd "<left>") #'my/zmk-keymap-left
      (kbd "<down>") #'my/zmk-keymap-down
      (kbd "<up>") #'my/zmk-keymap-up
      (kbd "<right>") #'my/zmk-keymap-right
      "0" #'my/zmk-keymap-row-start
      "^" #'my/zmk-keymap-row-start
      "$" #'my/zmk-keymap-row-end
      "H" #'my/zmk-keymap-prev-layer
      "L" #'my/zmk-keymap-next-layer
      (kbd "g t") #'my/zmk-keymap-next-layer
      (kbd "g T") #'my/zmk-keymap-prev-layer
      (kbd "g r") #'my/zmk-keymap-revert
      (kbd "g s") #'my/zmk-keymap-magit
      (kbd "TAB") #'my/zmk-keymap-next-layer
      (kbd "<backtab>") #'my/zmk-keymap-prev-layer
      (kbd "RET") #'my/zmk-keymap-edit
      "c" #'my/zmk-keymap-edit
      "i" #'my/zmk-keymap-edit
      "R" #'my/zmk-keymap-edit-raw
      "y" #'my/zmk-keymap-yank
      "p" #'my/zmk-keymap-paste
      "s" #'my/zmk-keymap-swap
      "t" #'my/zmk-keymap-set-trans
      "x" #'my/zmk-keymap-set-none
      "u" #'my/zmk-keymap-undo
      (kbd "C-r") #'my/zmk-keymap-redo
      "w" #'my/zmk-keymap-save
      (kbd "Z Z") (lambda () (interactive) (my/zmk-keymap-save) (my/zmk-keymap-quit))
      "o" #'my/zmk-keymap-open-raw
      "v" #'my/zmk-keymap-toggle-svg
      "b" #'my/zmk-keymap-build-both
      "P" #'my/zmk-keymap-build-and-publish
      "?" #'my/zmk-keymap-dispatch
      "," #'my/zmk-keymap-dispatch
      "q" #'my/zmk-keymap-quit
      (kbd "<escape>") #'my/zmk-keymap-cancel
      [down-mouse-1] #'ignore
      [drag-mouse-1] #'ignore
      [mouse-1] #'my/zmk-keymap-mouse-select
      [double-mouse-1] #'my/zmk-keymap-mouse-edit
      "1" (lambda () (interactive) (my/zmk-keymap-select-layer 0))
      "2" (lambda () (interactive) (my/zmk-keymap-select-layer 1))
      "3" (lambda () (interactive) (my/zmk-keymap-select-layer 2))
      "4" (lambda () (interactive) (my/zmk-keymap-select-layer 3))
      "5" (lambda () (interactive) (my/zmk-keymap-select-layer 4))
      "6" (lambda () (interactive) (my/zmk-keymap-select-layer 5))
      "7" (lambda () (interactive) (my/zmk-keymap-select-layer 6))
      "8" (lambda () (interactive) (my/zmk-keymap-select-layer 7))
      "9" (lambda () (interactive) (my/zmk-keymap-select-layer 8)))))

(with-eval-after-load 'evil
  (my/zmk--setup-evil-keys))

(with-eval-after-load 'evil-snipe
  (add-to-list 'evil-snipe-disabled-modes 'my/zmk-keymap-mode))

(defun my/zmk--disable-conflicting-minor-modes ()
  "Disable Evil minor modes (like `evil-snipe') that shadow `s' and `t'."
  (when (bound-and-true-p evil-snipe-local-mode)
    (evil-snipe-local-mode -1))
  (when (bound-and-true-p evil-snipe-override-local-mode)
    (evil-snipe-override-local-mode -1))
  (when (fboundp 'evil-normalize-keymaps)
    (evil-normalize-keymaps)))

(add-hook 'my/zmk-keymap-mode-hook #'my/zmk--disable-conflicting-minor-modes)

(defun my/zmk--refresh-all-buffers (&rest _)
  "Clear palette/image caches and re-render open ZMK buffers on theme change."
  (setq my/zmk--palette-cache nil)
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (derived-mode-p 'my/zmk-keymap-mode) my/zmk--doc)
        (when my/zmk--svg-cache (clrhash my/zmk--svg-cache))
        (my/zmk--render t)))))

(when (boundp 'enable-theme-functions)
  (add-hook 'enable-theme-functions #'my/zmk--refresh-all-buffers))

(defun my/zmk--schedule-resize (&optional _frame)
  "Debounced resize check that ignores temporary minibuffer/popup windows."
  (when (and (derived-mode-p 'my/zmk-keymap-mode)
             my/zmk--doc
             (my/zmk--svg-enabled-p)
             (not (minibufferp)))
    (let ((buf (current-buffer)))
      (when (timerp my/zmk--resize-timer)
        (cancel-timer my/zmk--resize-timer))
      (setq my/zmk--resize-timer
            (run-with-idle-timer
             0.12 nil
             (lambda ()
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq my/zmk--resize-timer nil)
                   (when (and (get-buffer-window buf t)
                              (not (active-minibuffer-window)))
                     (let ((next (my/zmk--svg-layout-metrics)))
                       (unless (equal next my/zmk--svg-layout)
                         (my/zmk--render t))))))))))))

(define-derived-mode my/zmk-keymap-mode special-mode "ZMK-Keymap"
  "Major mode for visually editing ZMK Sofle `.keymap' files."
  (setq truncate-lines t
        cursor-type nil
        buffer-read-only t)
  (setq-local line-spacing 0)
  (setq-local global-hl-line-mode nil)
  (setq-local hl-line-range-function (lambda () (cons (point-min) (point-min))))
  (setq-local evil-normal-state-cursor '(nil))
  (setq-local evil-motion-state-cursor '(nil))
  (setq-local evil-emacs-state-cursor '(nil))
  (setq-local left-fringe-width 0)
  (setq-local right-fringe-width 0)
  (when (bound-and-true-p hl-line-mode)
    (hl-line-mode -1))
  (when (bound-and-true-p display-line-numbers-mode)
    (display-line-numbers-mode -1))
  (when (bound-and-true-p evil-snipe-local-mode)
    (evil-snipe-local-mode -1))
  (when (bound-and-true-p evil-snipe-override-local-mode)
    (evil-snipe-override-local-mode -1))
  (when (fboundp 'evil-normalize-keymaps)
    (evil-normalize-keymaps))
  (add-hook 'window-size-change-functions #'my/zmk--schedule-resize nil t))

;;; Entry Point

;;;###autoload
(defun my/zmk-keymap-open (&optional file)
  "Open the visual ZMK Sofle keymap editor for FILE.
Defaults to `my/zmk-keymap-file' inside `my/zmk-keymap-repo-dir'."
  (interactive)
  (let* ((target (expand-file-name
                  (or file
                      (and buffer-file-name
                           (string-suffix-p ".keymap" buffer-file-name)
                           buffer-file-name)
                      (expand-file-name my/zmk-keymap-file my/zmk-keymap-repo-dir))))
         (doc (my/zmk-parse-file target))
         (buf (get-buffer-create (format "*ZMK Keymap: %s*" (file-name-nondirectory target)))))
    (switch-to-buffer buf)
    (my/zmk-keymap-mode)
    (setq my/zmk--doc doc
          my/zmk--layer-index 0
          my/zmk--selected 0
          my/zmk--swap-source nil
          my/zmk--undo-stack nil
          my/zmk--redo-stack nil
          my/zmk--modified nil
          my/zmk--edit-rev 0
          my/zmk--svg-cache (make-hash-table :test 'equal)
          my/zmk--svg-layout nil
          my/zmk--svg-strip-pos nil)
    (my/zmk--render t)))

(provide 'my-zmk-keymap)
;;; my-zmk-keymap.el ends here
