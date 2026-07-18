;nyquist plug-in
;version 4
;type analyze
;name "EQ Match - Compare"
;action "Comparing to reference..."
;info "Compares the selected clip to the reference captured with 'EQ Match - Analyze' (run that first, in this same Audacity session) and reports the difference as a label. Never changes the audio. Automatically uses whatever number of bands the reference was captured with -- no setting to match up here."

(defun overall-rms (sig)
  (let* ((n (snd-length sig 100000000))
         (sq (mult sig sig))
         (win (max 1 (min 10000 (round (/ n 2000.0)))))
         (env (s-avg sq win win op-average))
         (envlen (snd-length env 100000000))
         (final (s-avg env envlen envlen op-average))
         (val (snd-fetch (snd-copy final))))
    (if (and val (> val 0)) (sqrt val) 0.0)))

(defun band-db (band-sig full-rms)
  (let ((band-rms (overall-rms band-sig)))
    (if (or (<= band-rms 0) (<= full-rms 0))
        0.0
        (* 20.0 (/ (log (/ band-rms full-rms)) (log 10.0))))))

(defun format-db (x)
  (let* ((neg (< x 0))
         (ax (abs x))
         (scaled (round (* ax 10)))
         (whole (truncate (/ scaled 10)))
         (frac (- scaled (* whole 10))))
    (strcat (if neg "-" "") (format nil "~a" whole) "." (format nil "~a" frac))))

(defun bandpass-sig (sig lo hi)
  (lowpass8 (highpass8 sig lo) hi))

(defun crossover-freqs (n)
  (let* ((low 60.0) (high 24000.0) (result '()))
    (dotimes (i (- n 1))
      (setf result (append result (list (* low (expt (/ high low) (/ (+ i 1.0) n)))))))
    result))

(defun measure-bands (sig full-rms n)
  (if (= n 2)
      (list (band-db (lowpass8 sig 100) full-rms)
            (band-db (highpass8 sig 3000) full-rms))
      (let* ((cf (crossover-freqs n)) (result '()) (prev nil))
        (dolist (f cf)
          (let ((seg (if prev (bandpass-sig sig prev f) (lowpass8 sig f))))
            (setf result (append result (list (band-db seg full-rms)))))
          (setf prev f))
        (append result (list (band-db (highpass8 sig prev) full-rms))))))

;; Build "B1: x.x dB  B2: y.y dB  ..." diff report, walking both lists
;; together with cdr rather than repeated nth (avoids re-scanning).
(defun diffs-report (ref-bands target-bands)
  (let ((s "") (i 1) (rb ref-bands) (tb target-bands))
    (dotimes (k (length ref-bands))
      (let ((d (- (nth 0 rb) (nth 0 tb))))
        (setf s (strcat s (format nil "B~a: ~a dB  " i (format-db d)))))
      (setf rb (cdr rb))
      (setf tb (cdr tb))
      (setf i (+ i 1)))
    s))

;; --- Measure this (target) clip ---
(setf mono-sig (snd-copy (to-mono *track*)))
(setf full-rms (overall-rms mono-sig))

(if (not (and (boundp '*scratch*) (listp *scratch*) (= (length *scratch*) 2)))
    "No reference found. Run 'EQ Match - Analyze' first, in this same Audacity session."
    (let* ((num-bands (nth 0 *scratch*)) (ref-bands (nth 1 *scratch*)))
      (if (not (and (integerp num-bands) (listp ref-bands) (= (length ref-bands) num-bands)))
          "Stored reference looks corrupted. Run 'EQ Match - Analyze' again."
          (let* ((target-bands (measure-bands mono-sig full-rms num-bands))
                 (label-text (diffs-report ref-bands target-bands)))
            (list (list 0.0 (get-duration 1) label-text))))))
