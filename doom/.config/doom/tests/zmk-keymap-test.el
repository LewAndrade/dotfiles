;;; zmk-keymap-test.el --- Tests for visual ZMK keymap editor -*- lexical-binding: t; -*-

(require 'ert)

(let ((lisp-dir (expand-file-name "../lisp" (file-name-directory load-file-name))))
  (add-to-list 'load-path lisp-dir))

(require 'my-zmk-keymap)

(defconst my/zmk-test-sample-keymap
  "/*
 * Sample Sofle keymap
 */
#include <behaviors.dtsi>
#include <dt-bindings/zmk/bt.h>
#include <dt-bindings/zmk/keys.h>

#define BASE 0
#define LOWER 1

/ {
    conditional_layers {
        compatible = \"zmk,conditional-layers\";

        adjust_layer {
            if-layers = <1 2>;
            then-layer = <3>;
        };
    };

    macros {
        accute_a: accute_a {
            compatible = \"zmk,behavior-macro\";
            #binding-cells = <0>;
            bindings = <&kp LS(U) &kp RET>;
            label = \"ACCUTE_A\";
        };
    };

    keymap {
        compatible = \"zmk,keymap\";

        default_layer {
            display-name = \"default\";
            // keep this comment intact
            bindings = <
&kp GRAVE  &kp N1 &kp N2 &kp N3 &kp N4 &kp N5                   &kp N6 &kp N7 &kp N8 &kp N9 &kp N0 &kp MINUS
&kp TAB    &kp Q  &kp W  &kp E  &kp R  &kp T                    &kp Y  &kp U  &kp I  &kp O  &kp P  &kp BSPC
&mt LCTRL ESC &kp A &kp S &kp D &kp F  &kp G                    &kp H  &kp J  &kp K  &kp L  &kp SEMI &kp SINGLE_QUOTE
&kp LSHFT  &kp Z  &kp X  &kp C  &kp V  &kp B &kp C_MUTE &kp K_LOCK &kp N &kp M &kp COMMA &kp DOT &kp FSLH &kp RSHFT
                  &kp LCTRL &kp LALT &kp LGUI &mo 1 &kp RET &kp SPACE &mo 2 &kp RGUI &kp RALT &kp RCTRL
            >;

            sensor-bindings =
                <&inc_dec_kp C_VOLUME_DOWN C_VOLUME_UP>,
                <&inc_dec_kp C_AC_SCROLL_UP C_AC_SCROLL_DOWN>;
        };

        lower_layer {
            display-name = \"lower\";
            bindings = <
&kp F1 &kp F2 &kp F3 &kp F4 &kp F5 &kp F6 &kp F7 &kp F8 &kp F9 &kp F10 &kp F11 &kp F12
&bt BT_CLR &bt BT_SEL 0 &bt BT_SEL 1 &trans &trans &trans &trans &trans &trans &trans &kp LS(LG(NUMBER_4)) &trans
&trans &trans &trans &trans &trans &trans &accute_a &trans &trans &trans &trans &trans
&trans &trans &trans &trans &trans &trans &trans &trans &trans &trans &trans &trans &trans &trans
              &trans &trans &trans &trans &trans &kp LG(LA(SPACE)) &trans &trans &trans &trans
            >;
        };
    };
};
")

(ert-deftest my/zmk-parse-extracts-layers-bindings-sensors-macros-and-conditionals ()
  (let ((doc (my/zmk-parse-string my/zmk-test-sample-keymap "sample.keymap")))
    (should (= 2 (length (my/zmk-document-layers doc))))
    (let ((l0 (nth 0 (my/zmk-document-layers doc)))
          (l1 (nth 1 (my/zmk-document-layers doc))))
      (should (equal "default" (my/zmk-layer-display-name l0)))
      (should (= 60 (length (my/zmk-layer-bindings l0))))
      (should (equal "&mt LCTRL ESC" (nth 24 (my/zmk-layer-bindings l0))))
      (should (equal "&kp C_MUTE" (nth 42 (my/zmk-layer-bindings l0))))
      (should (equal "&kp K_LOCK" (nth 43 (my/zmk-layer-bindings l0))))
      (should (equal '("&inc_dec_kp C_VOLUME_DOWN C_VOLUME_UP"
                       "&inc_dec_kp C_AC_SCROLL_UP C_AC_SCROLL_DOWN")
                     (my/zmk-layer-sensors l0)))
      (should (equal "lower" (my/zmk-layer-display-name l1)))
      (should (= 60 (length (my/zmk-layer-bindings l1))))
      (should (equal "&bt BT_SEL 0" (nth 13 (my/zmk-layer-bindings l1))))
      (should (equal "&kp LS(LG(NUMBER_4))" (nth 22 (my/zmk-layer-bindings l1))))
      (should (equal "&accute_a" (nth 30 (my/zmk-layer-bindings l1))))
      (should (equal "&kp LG(LA(SPACE))" (nth 55 (my/zmk-layer-bindings l1))))
      (should (null (my/zmk-layer-sensors l1))))
    ;; Custom macro discovered
    (should (assoc "&accute_a" (my/zmk-document-custom-behaviors doc)))
    ;; Conditional layer discovered
    (should (= 1 (length (my/zmk-document-conditionals doc))))
    (should (equal '(1 2) (plist-get (car (my/zmk-document-conditionals doc)) :if-layers)))
    (should (= 3 (plist-get (car (my/zmk-document-conditionals doc)) :then-layer)))))

(ert-deftest my/zmk-surgical-serialize-preserves-surrounding-devicetree ()
  (let* ((doc (my/zmk-parse-string my/zmk-test-sample-keymap "sample.keymap"))
         (l0 (nth 0 (my/zmk-document-layers doc))))
    (setf (nth 0 (my/zmk-layer-bindings l0)) "&kp ESC"
          (my/zmk-layer-dirty l0) t)
    (let* ((out (my/zmk-serialize-document doc))
           (reparsed (my/zmk-parse-string out "sample.keymap")))
      ;; Surrounding comments, macros, defines, and untouched layer stay intact
      (should (string-match-p "#define BASE 0" out))
      (should (string-match-p "// keep this comment intact" out))
      (should (string-match-p "accute_a: accute_a" out))
      (should (string-match-p "conditional_layers" out))
      ;; Updated key took effect and all 60 bindings remain intact
      (should (= 60 (length (my/zmk-layer-bindings (nth 0 (my/zmk-document-layers reparsed))))))
      (should (equal "&kp ESC" (nth 0 (my/zmk-layer-bindings (nth 0 (my/zmk-document-layers reparsed))))))
      (should (equal "&mt LCTRL ESC" (nth 24 (my/zmk-layer-bindings (nth 0 (my/zmk-document-layers reparsed))))))
      (should (equal "&kp LG(LA(SPACE))" (nth 55 (my/zmk-layer-bindings (nth 1 (my/zmk-document-layers reparsed)))))))))

(ert-deftest my/zmk-add-sensor-and-new-layer-roundtrip ()
  (let* ((doc (my/zmk-parse-string my/zmk-test-sample-keymap "sample.keymap"))
         (l1 (nth 1 (my/zmk-document-layers doc))))
    ;; Add sensor-bindings to a layer that originally lacked them
    (setf (my/zmk-layer-sensors l1) '("&inc_dec_kp PG_UP PG_DN" "&inc_dec_kp LEFT RIGHT")
          (my/zmk-layer-dirty l1) t)
    ;; Append a brand-new layer
    (let ((new-layer (my/zmk-layer-create
                      :node-name "nav_layer"
                      :display-name "nav"
                      :bindings (make-list 60 "&trans")
                      :dirty t)))
      (setf (my/zmk-document-layers doc)
            (append (my/zmk-document-layers doc) (list new-layer))))
    (let* ((out (my/zmk-serialize-document doc))
           (reparsed (my/zmk-parse-string out "sample.keymap")))
      (should (= 3 (length (my/zmk-document-layers reparsed))))
      (should (equal '("&inc_dec_kp PG_UP PG_DN" "&inc_dec_kp LEFT RIGHT")
                     (my/zmk-layer-sensors (nth 1 (my/zmk-document-layers reparsed)))))
      (should (equal "nav" (my/zmk-layer-display-name (nth 2 (my/zmk-document-layers reparsed)))))
      (should (= 60 (length (my/zmk-layer-bindings (nth 2 (my/zmk-document-layers reparsed)))))))))

(ert-deftest my/zmk-editor-navigation-swap-and-undo ()
  (let ((tmp (make-temp-file "zmk-test-" nil ".keymap")))
    (unwind-protect
        (progn
          (with-temp-file tmp (insert my/zmk-test-sample-keymap))
          (my/zmk-keymap-open tmp)
          (unwind-protect
              (progn
                (should (= 0 my/zmk--selected))
                (my/zmk-keymap-right)
                (should (= 1 my/zmk--selected))
                (my/zmk-keymap-down)
                (should (= 13 my/zmk--selected))
                (my/zmk-keymap-row-end)
                (should (= 23 my/zmk--selected))
                (my/zmk-keymap-row-start)
                (should (= 12 my/zmk--selected))
                ;; Move down to row 4 (thumb) and row 5 (encoder)
                (my/zmk-keymap-down)
                (my/zmk-keymap-down)
                (my/zmk-keymap-down)
                (should (= 50 my/zmk--selected))
                (my/zmk-keymap-down)
                (should (= 60 my/zmk--selected))
                ;; Swap key 0 and key 1
                (setq my/zmk--selected 0)
                (my/zmk-keymap-swap)
                (setq my/zmk--selected 1)
                (my/zmk-keymap-swap)
                (should (equal "&kp N1" (nth 0 (my/zmk-layer-bindings (my/zmk--current-layer)))))
                (should (equal "&kp GRAVE" (nth 1 (my/zmk-layer-bindings (my/zmk--current-layer)))))
                ;; Undo restores both
                (my/zmk-keymap-undo)
                (should (equal "&kp GRAVE" (nth 0 (my/zmk-layer-bindings (my/zmk--current-layer)))))
                (should (equal "&kp N1" (nth 1 (my/zmk-layer-bindings (my/zmk--current-layer)))))
                ;; Redo reapplies swap
                (my/zmk-keymap-redo)
                (should (equal "&kp N1" (nth 0 (my/zmk-layer-bindings (my/zmk--current-layer)))))
                ;; Save writes to disk and clears modified flag
                (my/zmk-keymap-save)
                (should-not my/zmk--modified)
                (let ((on-disk (my/zmk-parse-file tmp)))
                  (should (equal "&kp N1" (nth 0 (my/zmk-layer-bindings (nth 0 (my/zmk-document-layers on-disk))))))))
            (kill-buffer (current-buffer))))
      (delete-file tmp))))

(ert-deftest my/zmk-keycap-labels-handle-modifiers-and-behaviors ()
  (let ((doc (my/zmk-parse-string my/zmk-test-sample-keymap "sample.keymap")))
    (let ((kp (my/zmk--format-keycap-lines doc "&kp LG(LA(SPACE))"))
          (mt (my/zmk--format-keycap-lines doc "&mt LCTRL ESC"))
          (mo (my/zmk--format-keycap-lines doc "&mo 1"))
          (bt (my/zmk--format-keycap-lines doc "&bt BT_SEL 2")))
      (should (equal "SPC" (plist-get kp :top)))
      (should (equal "⌘⌥" (plist-get kp :bot)))
      (should (equal "ESC" (plist-get mt :top)))
      (should (equal "H:^L" (plist-get mt :bot)))
      (should (equal "lower" (plist-get mo :top)))
      (should (equal "MO" (plist-get mo :bot)))
      (should (equal "BT 2" (plist-get bt :top))))))

(provide 'zmk-keymap-test)
;;; zmk-keymap-test.el ends here
