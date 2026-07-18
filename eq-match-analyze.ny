;nyquist plug-in
;version 4
;type process
;name "EQ Match - Analyze"
;action "Analyzing..."
;info "Measures the spectral balance of the selected clip and stores it in memory as the reference for 'EQ Match - Compare' and 'EQ Match - Apply'.\n\nRun this any time you want to (re)capture a reference -- it always just measures and stores, so there's no mode to get stuck on. Running it again simply overwrites the previous reference.\n\nNumber of bands: 2 gives the same broad Bass/Treble behavior as Audacity's own Bass and Treble effect (fixed shelf points at 100 Hz and 3000 Hz). Higher band counts give more localized, surgical matching across the spectrum (60 Hz-24 kHz), but are more prone to artifacts, especially with large corrections -- start low and increase only if you need it.\n\nNOTE: the reference only lasts for the current Audacity session.\nNOTE: assumes MONO source tracks."
;control num-bands "Number of bands" int "" 2 2 20

;; ---------------------------------------------------------------------
;; Overall RMS level of a whole sound, returned as a single number.
;; Reduces in two safe stages to avoid s-avg's "stepsize too big" error
;; on long selections.
;; ---------------------------------------------------------------------
(defun overall-rms (sig)
  (let* ((n (snd-length sig 100000000))
         (sq (mult sig sig))
         (win (max 1 (min 10000 (round (/ n 2000.0)))))
         (env (s-avg sq win win op-average))
         (envlen (snd-length env 100000000))
         (final (s-avg env envlen envlen op-average))
         (val (snd-fetch (snd-copy final))))
    (if (and val (> val 0)) (sqrt val) 0.0)))

;; Level of a filtered band relative to the whole signal, in dB.
(defun band-db (band-sig full-rms)
  (let ((band-rms (overall-rms band-sig)))
    (if (or (<= band-rms 0) (<= full-rms 0))
        0.0
        (* 20.0 (/ (log (/ band-rms full-rms)) (log 10.0))))))

;; Manual 1-decimal formatting (Nyquist's FORMAT lacks ~,1f).
(defun format-db (x)
  (let* ((neg (< x 0))
         (ax (abs x))
         (scaled (round (* ax 10)))
         (whole (truncate (/ scaled 10)))
         (frac (- scaled (* whole 10))))
    (strcat (if neg "-" "") (format nil "~a" whole) "." (format nil "~a" frac))))

;; Crude bandpass built from cascaded highpass8 + lowpass8.
(defun bandpass-sig (sig lo hi)
  (lowpass8 (highpass8 sig lo) hi))

;; ---------------------------------------------------------------------
;; N-1 crossover frequencies for N bands (N >= 3), log-spaced between
;; 60 Hz and 24 kHz. N=2 is handled separately (fixed shelf points, not
;; a strict partition -- see measure-bands).
;; ---------------------------------------------------------------------
(defun crossover-freqs (n)
  (let* ((low 60.0) (high 24000.0) (result '()))
    (dotimes (i (- n 1))
      (setf result (append result (list (* low (expt (/ high low) (/ (+ i 1.0) n)))))))
    result))

;; ---------------------------------------------------------------------
;; Measure N band levels (relative to full-rms) for the given signal.
;; N=2: independent low-shelf/high-shelf measurement with an untouched
;;      middle region, matching Audacity's Bass and Treble effect.
;; N>=3: a strict contiguous partition of the spectrum into N bands.
;; ---------------------------------------------------------------------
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

;; Build a multi-line "Band k: x.x dB" report string.
(defun bands-report (bands)
  (let ((s "") (i 1))
    (dolist (b bands)
      (setf s (strcat s (format nil "Band ~a: ~a dB~%" i (format-db b))))
      (setf i (+ i 1)))
    s))

;; ---------------------------------------------------------------------
;; Measure and store.
;; ---------------------------------------------------------------------
(setf mono-sig (snd-copy (to-mono *track*)))
(setf full-rms (overall-rms mono-sig))
(setf bands (measure-bands mono-sig full-rms num-bands))
(setf *scratch* (list num-bands bands))

(strcat (format nil "Reference captured (~a bands).~%~%" num-bands) (bands-report bands))
