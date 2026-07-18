;nyquist plug-in
;version 4
;type process
;name "EQ Match - Apply"
;action "Applying correction..."
;info "Applies an EQ correction toward the reference captured with 'EQ Match - Analyze' (run that first, in this same Audacity session). Modifies the audio. Automatically uses whatever number of bands the reference was captured with -- no setting to match up here.\n\nUse 'EQ Match - Compare' first if you just want to preview the numbers without changing anything."
;control max-correction "Safety limit: max correction per band (dB)" real "dB" 6 0 24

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

;; Clamped per-band dB corrections, walking both lists together with cdr.
(defun compute-clamped-diffs (ref-bands target-bands limit)
  (let ((result '()) (rb ref-bands) (tb target-bands))
    (dotimes (k (length ref-bands))
      (let* ((d (- (nth 0 rb) (nth 0 tb)))
             (c (max (- limit) (min limit d))))
        (setf result (append result (list c))))
      (setf rb (cdr rb))
      (setf tb (cdr tb)))
    result))

;; ---------------------------------------------------------------------
;; Band CENTER frequencies (N of them), log-spaced 60 Hz - 24 kHz.
;; ---------------------------------------------------------------------
(defun band-centers (n)
  (let* ((low 60.0) (high 24000.0) (result '()))
    (dotimes (i n)
      (setf result (append result
        (list (* low (expt (/ high low) (/ (+ i 0.5) n)))))))
    result))

;; ---------------------------------------------------------------------
;; The dB response, at frequency f, of a UNIT-gain (1 dB) eq-band peaking
;; filter centered at `center` with half-gain width `width-oct` (octaves),
;; at the current sample rate. This is the REAL RBJ cookbook peaking-EQ
;; biquad magnitude response -- NOT a Gaussian approximation.
;;
;; Why this matters: real biquad peaking filters have much wider skirts
;; than a Gaussian (e.g. ~2x the contribution one octave out, ~10x two
;; octaves out). An earlier version modeled these as Gaussians, so the
;; overlap-compensation below under-counted how much distant bands bleed
;; into each other. With many bands that error accumulated into a peak
;; that grew and migrated up-spectrum as band count rose. Using the true
;; biquad response makes the compensation correct at any band count.
;;
;; RBJ peaking EQ coefficients (gain in dB -> A = 10^(dB/40)):
;;   w0    = 2*pi*center/srate
;;   BW->Q: Q = 1 / (2 * sinh( (ln2/2) * width * w0/sin(w0) ))
;;   alpha = sin(w0) / (2*Q)
;;   b0=1+alpha*A  b1=-2cos(w0)  b2=1-alpha*A
;;   a0=1+alpha/A  a1=-2cos(w0)  a2=1-alpha/A
;; Evaluate |H(e^jw)| at w = 2*pi*f/srate; return 20*log10 of it.
;; ---------------------------------------------------------------------
(defun biquad-peak-db (f center width-oct srate)
  (let* ((a-amp (expt 10.0 (/ 1.0 40.0)))          ; 1 dB reference gain
         (w0 (/ (* 2.0 3.14159265358979 center) srate))
         (sinw0 (sin w0))
         (cosw0 (cos w0))
         ;; guard sin(w0) away from 0 (only near DC, not in our range)
         (w0-over-sin (if (< (abs sinw0) 0.000001) 1.0 (/ w0 sinw0)))
         ;; sinh(x) = (e^x - e^-x)/2, computed directly in case XLISP
         ;; lacks a built-in sinh.
         (sh-arg (* (/ (log 2.0) 2.0) width-oct w0-over-sin))
         (sh (/ (- (exp sh-arg) (exp (- sh-arg))) 2.0))
         (q (/ 1.0 (* 2.0 sh)))
         (alpha (/ sinw0 (* 2.0 q)))
         (b0 (+ 1.0 (* alpha a-amp)))
         (b1 (* -2.0 cosw0))
         (b2 (- 1.0 (* alpha a-amp)))
         (a0 (+ 1.0 (/ alpha a-amp)))
         (a1 (* -2.0 cosw0))
         (a2 (- 1.0 (/ alpha a-amp)))
         ;; evaluate transfer function at frequency f
         (w (/ (* 2.0 3.14159265358979 f) srate))
         (cw (cos w)) (sw (sin w))
         (c2w (cos (* 2.0 w))) (s2w (sin (* 2.0 w)))
         ;; numerator   b0 + b1 e^-jw + b2 e^-2jw
         (num-re (+ b0 (* b1 cw) (* b2 c2w)))
         (num-im (- 0.0 (* b1 sw) (* b2 s2w)))
         ;; denominator a0 + a1 e^-jw + a2 e^-2jw
         (den-re (+ a0 (* a1 cw) (* a2 c2w)))
         (den-im (- 0.0 (* a1 sw) (* a2 s2w)))
         (num-mag (sqrt (+ (* num-re num-re) (* num-im num-im))))
         (den-mag (sqrt (+ (* den-re den-re) (* den-im den-im))))
         (mag (/ num-mag den-mag)))
    (if (> mag 0.0)
        (* 20.0 (/ (log mag) (log 10.0)))
        0.0)))

;; Unit-response wrapper used by the interaction matrix. Uses the current
;; sound sample rate so the model matches the filters actually applied.
(defun bell-unit-db (f center width-oct)
  (biquad-peak-db f center width-oct *sound-srate*))

;; ---------------------------------------------------------------------
;; Because the per-band bell filters OVERLAP, applying each band's raw
;; desired correction makes the summed response overshoot (neighbors add
;; their tails on top of each other). To hit the desired correction at
;; each band center, we solve  M * applied = desired, where M[i][j] is
;; the unit-gain response of band j's filter at band i's center.
;; `applied` are the gains actually fed to the filters.
;;
;; Solved with Gaussian elimination with partial pivoting. N is small
;; (2-20) and M is diagonally dominant, so this is cheap and stable.
;; ---------------------------------------------------------------------
(defun build-interaction-matrix (centers width-oct)
  (mapcar
   #'(lambda (fc)
       (mapcar #'(lambda (cj) (bell-unit-db fc cj width-oct)) centers))
   centers))

;; Solve an augmented n x (n+1) system stored as a Lisp array of arrays.
;; Returns the solution as a Lisp list.
(defun solve-augmented (aug n)
  (dotimes (col n)
    ;; partial pivot
    (let ((piv col) (best (abs (aref (aref aug col) col))) (r (+ col 1)))
      (dotimes (dummy (- n col 1))
        (let ((v (abs (aref (aref aug r) col))))
          (when (> v best) (setf best v) (setf piv r)))
        (setf r (+ r 1)))
      (when (/= piv col)
        (let ((tmp (aref aug col)))
          (setf (aref aug col) (aref aug piv))
          (setf (aref aug piv) tmp))))
    ;; normalize pivot row
    (let ((d (aref (aref aug col) col)))
      (when (> (abs d) 0.000000000001)
        (let ((c2 0))
          (dotimes (dummy (+ n 1))
            (setf (aref (aref aug col) c2) (/ (aref (aref aug col) c2) d))
            (setf c2 (+ c2 1))))))
    ;; eliminate from other rows
    (let ((r 0))
      (dotimes (dummy n)
        (when (/= r col)
          (let ((factor (aref (aref aug r) col)) (c3 0))
            (dotimes (dummy2 (+ n 1))
              (setf (aref (aref aug r) c3)
                    (- (aref (aref aug r) c3) (* factor (aref (aref aug col) c3))))
              (setf c3 (+ c3 1)))))
        (setf r (+ r 1)))))
  (let ((result '()))
    (dotimes (row n)
      (setf result (append result (list (aref (aref aug row) n)))))
    result))

;; Compute overlap-compensated applied gains from the desired per-band
;; corrections (a Lisp list of N dB values).
(defun compensate-gains (desired centers width-oct)
  (let* ((n (length desired))
         (m (build-interaction-matrix centers width-oct))
         (aug (make-array n))
         (i 0))
    (dotimes (dummy n)
      (let ((row (make-array (+ n 1))) (mr (nth i m)) (j 0))
        (dotimes (dummy2 n)
          (setf (aref row j) (nth j mr))
          (setf j (+ j 1)))
        (setf (aref row n) (nth i desired))
        (setf (aref aug i) row))
      (setf i (+ i 1)))
    (solve-augmented aug n)))

;; ---------------------------------------------------------------------
;; Apply N corrections to sig.
;; N=2: the original two independent shelf filters (100 Hz / 3000 Hz),
;;      kept because it exactly matches Audacity's Bass and Treble.
;; N>=3: an all-bell cascade with OVERLAP-COMPENSATED gains. Every band
;;      uses the same filter (eq-band), so there's no shelf spillover to
;;      create a V-shape, and the gains are pre-corrected (via
;;      compensate-gains) so the overlapping bells sum to the desired
;;      curve instead of overshooting in the middle.
;;
;; overlap-factor ~1.2: each bell's half-gain width is 1.2x the band
;; spacing. This value was chosen by simulating the summed response and
;; minimizing worst-case ripple across the 100 Hz-15 kHz voice range
;; (~0.2-0.3 dB at 6+ bands). With gains compensated for overlap, this
;; factor mainly controls smoothness between centers. If a slight peak
;; appears where two widely-spaced upper bands meet, using MORE bands
;; (8-12) closes that gap more effectively than changing this factor.
;; ---------------------------------------------------------------------
(defun apply-correction (sig n diffs-clamped)
  (if (= n 2)
      (eq-highshelf (eq-lowshelf sig 100 (nth 0 diffs-clamped)) 3000 (nth 1 diffs-clamped))
      (let* ((centers (band-centers n))
             (overlap-factor 1.2)
             (width (* overlap-factor
                       (/ (/ (log (/ 24000.0 60.0)) (log 2.0)) n)))
             (applied (compensate-gains diffs-clamped centers width))
             (result sig)
             (k 0))
        (dotimes (dummy n)
          (setf result (eq-band result (nth k centers) (nth k applied) width))
          (setf k (+ k 1)))
        result)))



;; --- Measure this (target) clip ---
(setf mono-sig (snd-copy (to-mono *track*)))
(setf full-rms (overall-rms mono-sig))

(if (not (and (boundp '*scratch*) (listp *scratch*) (= (length *scratch*) 2)))
    "No reference found. Run 'EQ Match - Analyze' first, in this same Audacity session."
    (let* ((num-bands (nth 0 *scratch*)) (ref-bands (nth 1 *scratch*)))
      (if (not (and (integerp num-bands) (listp ref-bands) (= (length ref-bands) num-bands)))
          "Stored reference looks corrupted. Run 'EQ Match - Analyze' again."
          (let* ((target-bands (measure-bands mono-sig full-rms num-bands))
                 (diffs (compute-clamped-diffs ref-bands target-bands max-correction)))
            ;; extract-abs pins the output back to exactly the original
            ;; selection length as a defensive measure.
            (extract-abs 0 (get-duration 1) (apply-correction mono-sig num-bands diffs))))))
