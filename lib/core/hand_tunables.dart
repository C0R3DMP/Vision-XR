import 'dart:convert';
import 'dart:io';


/// Every number the hands run on, in one place. Loaded from
/// `hands_tunables.json` in the app's external files dir when it exists, and
/// changed live over adb without a rebuild:
///
///     adb shell am broadcast -a dev.orion.vision.COMMAND --es text "hands:set pinchOnM=0.022"
///
/// Defaults: Orion MR's hands design, adjusted where this app's pipeline differs.
class HandTunables {
  /// How the pinch is read:
  ///
  /// * 'ratio' (default since 2026-11-17): the tip distance over the hand's
  ///   own size (wrist to middle knuckle), so a hand 20 cm from the camera
  ///   reads like one at 50 cm; a press below [pinchOnRatio], a release when
  ///   the fingers open to [pinchReleaseScale] times the closed distance (at
  ///   least [pinchReleaseMarginRatio] more, within [pinchReleaseMinRatio] to
  ///   [pinchReleaseMaxRatio]) or open fast ([pinchOpenSpeedRatio]).
  /// * 'metres': the earlier fixed thresholds [pinchOnM] and [pinchOffM].
  String pinchMode = 'ratio';

  // Pinch, metres between the thumb tip and the index tip ('metres' mode).
  double pinchOnM = 0.026;
  double pinchOffM = 0.042;

  /// Ratio mode: the tip distance over the wrist-to-middle-knuckle length
  /// (about 9.5 cm on an adult hand, so 0.30 is about 2.9 cm). My
  /// presses read 0.75 to 2.5 cm (one test, 18 presses, median 1.5),
  /// so 0.30 takes them all. Also the 2D fallback when no world landmarks come.
  double pinchOnRatio = 0.30;

  /// Old 2D fallback release ('metres' mode only).
  double pinchOffRatio = 0.46;

  /// Arming (ratio mode): the fingers must be seen this far apart (about
  /// 3.4 cm) for [armOpenMs] before a pinch can fire, also after a release,
  /// so a release that opens only a little does not press again at once.
  double pinchArmRatio = 0.36;

  /// Release (ratio mode): at [pinchReleaseScale] times the closed distance
  /// (the smallest two-frame mean while pressed), at least the closed
  /// distance plus [pinchReleaseMarginRatio] (about 0.7 cm, above the
  /// landmarks' noise), kept within [pinchReleaseMinRatio] (1.7 cm) and
  /// [pinchReleaseMaxRatio] (3.8 cm; the old fixed release was 4.2 cm, which
  /// I had to open well past: my releases read 4.2 to 6.2 cm).
  double pinchReleaseScale = 1.6;
  double pinchReleaseMarginRatio = 0.07;
  double pinchReleaseMinRatio = 0.18;
  double pinchReleaseMaxRatio = 0.40;

  /// Release (ratio mode) at once when the fingers open faster than this
  /// (hand sizes per second; 1.3 is about 0.12 m/s) and are already
  /// [pinchOpenRiseRatio] past the closed distance, before the threshold.
  double pinchOpenSpeedRatio = 1.3;
  double pinchOpenRiseRatio = 0.05;

  /// A pinch fires at once when the fingers were closing at least this fast
  /// over the last two intervals (the fast path), else after
  /// [confirmFrames] frames of contact.
  double closeSpeedMps = 0.12;
  int confirmFrames = 2;

  /// The fingers must be seen apart this long before a pinch can fire: a
  /// hand that enters the view already pinched, or a resting hand drifting
  /// under the threshold, cannot press.
  int armOpenMs = 90;

  /// Pinch sensitivity (Settings > Developer, `hands:set pinchSensitivity=`):
  /// 'normal' or 'high'. High presses 0.02 sooner at every distance, adds
  /// 0.01 to the near-camera allowance and to the contact by motion's
  /// margin, and takes a 0.01 smaller step.
  String pinchSensitivity = 'normal';

  /// Near the camera (in one test: 436 of 455 hand frames nearer than
  /// 25 cm, my presses there read 0.25 to 0.30 and runs of hovers at 0.30
  /// to 0.39 went by without a press) the tips never read as close as they
  /// do farther away. Between [pinchNearStartM] and [pinchNearFullM] of
  /// hand depth the press and arming thresholds rise linearly by up to
  /// [pinchNearBoostRatio] (0.30 becomes 0.36 at 10 cm and nearer).
  double pinchNearStartM = 0.20;
  double pinchNearFullM = 0.10;
  double pinchNearBoostRatio = 0.06;

  /// Contact by motion: armed fingers whose ratio stepped down by at least
  /// [pinchMotionDropRatio] (the mean of the frames 200 to 550 ms old
  /// against the mean of the newest ones) and stopped there, within
  /// [pinchMotionAboveRatio] of the press threshold, press although they
  /// never read under it (a real pinch whose landmarks stop short).
  /// [pinchMotionSpeedRatio] is kept for files that hold it; unused.
  bool pinchMotion = true;
  double pinchMotionDropRatio = 0.08;
  double pinchMotionSpeedRatio = 0.3;
  double pinchMotionAboveRatio = 0.05;

  /// The tip distance the ratio uses: 'max' (the larger of the 3D tips and
  /// the image tips at the hand's depth, as since #49) or '3d' (the world
  /// landmarks only).
  String pinchDistance = 'max';

  /// The hand's size the ratio divides by: 'palm' (wrist to middle knuckle on
  /// each frame, as since #49) or 'bones' (the median of four bone lengths,
  /// each scaled to the wrist to middle knuckle length, over
  /// [pinchScaleFrames] frames). 'bones' moved the release by a frame in the
  /// synthetic release suite, so it is a switch, not the default.
  String pinchScale = 'palm';
  int pinchScaleFrames = 7;

  /// Logs a `gesture` row "pinch near-miss" when armed fingers dip toward a
  /// pinch and open again without a press (the minimum ratio, the 3D and
  /// image parts, the depth and the closing speed), so the next session
  /// shows the misses that remain.
  bool pinchTrace = true;

  /// A track must be this many frames old to press.
  int minTrackFrames = 3;

  /// A release needs this many frames apart, or one frame this far beyond
  /// [pinchOffM] ('metres' mode). In ratio mode a release on a frame that
  /// passes the confidence gate is immediate; one on a frame that fails it
  /// needs this many.
  int releaseFrames = 2;
  double releaseFastExtraM = 0.015;

  /// Dropouts shorter than this hold the press.
  int dropoutHoldMs = 250;

  /// The confidence gate: handedness score and the share of landmarks inside
  /// the image.
  double minScore = 0.55;
  double minInFrame = 0.7;

  /// Rewind at press: the press uses the ray from just before the fingers
  /// started closing, looking back at most this far.
  int rewindMs = 150;

  /// Freeze while pressed: the pointer holds still until the ray has moved
  /// this far (degrees), so a tap does not wobble off a small target. On the
  /// phone at 11 to 18 Hz the ray jittered past 1.2 degrees during most taps
  /// (2026-11-16, gesture rows: taps of 184 ms logged as 35 px drags), so
  /// buttons lost their taps.
  double pressSlopDeg = 3.0;

  // One euro on the ray, in degrees of yaw and pitch. 1.0 Hz and beta 0.15
  // since 2026-11-17 (was 1.4 and 0.035): on synthetic jittered landmark
  // streams at 12.5 and 25 Hz (test/hands/one_euro_tuning_test.dart) the
  // still hand's jitter is 16% lower and the lag behind an aimed sweep 55%
  // lower at 40 deg/s and 22% lower at 5 deg/s, measured on the phone
  // (hands_jit_deg).
  static const double rayMinCutoffDefault = 1.0;
  static const double rayBetaDefault = 0.15;
  double rayMinCutoffHz = rayMinCutoffDefault;
  double rayBeta = rayBetaDefault;

  /// The ray filter's pair: 'new' (1.0 Hz, 0.15), 'previous' (1.4 Hz, 0.035,
  /// the values I used through 2026-11-17) or 'custom' (the numbers
  /// as set; any `hands:set rayMinCutoffHz=...` or `rayBeta=...` makes it so).
  /// Settings > Developer switches between new and previous.
  String rayFilter = 'new';
  static const double rayMinCutoffPrevious = 1.4;
  static const double rayBetaPrevious = 0.035;

  /// Push and pull while holding a window (grab depth); [pushGain] is its
  /// gain when on.
  bool pushEnabled = true;
  double rayDCutoffHz = 1.0;

  // One euro on the hand's depth (metres) and on the pinch distance (the
  // ring drawn between the fingers only: the press and the release read the
  // distance unfiltered, less smoothing than the ray).
  double depthMinCutoffHz = 1.5;
  double depthBeta = 25;
  double pinchMinCutoffHz = 8.0;

  /// Predict the ray forward: by the measured capture-to-pointer latency
  /// minus the passthrough's own latency (so the pointer meets the hand the
  /// wearer sees), clamped to [0, maxPredictMs]. [predictMs] >= 0 overrides.
  int maxPredictMs = 50;
  int predictMs = -1;

  /// The user's hand against MediaPipe's average hand (world landmarks are
  /// in an average hand's metres).
  double handScale = 1.0;

  /// Poke: the index tip within this distance in front of a plane hovers it,
  /// at or through it presses, back out past [pokeReleaseM] releases.
  bool pokeEnabled = true;
  double pokeHoverM = 0.06;
  double pokePressM = 0.0;
  double pokeReleaseM = 0.025;

  /// Only planes nearer than this can be poked (arm's reach).
  double pokeMaxDistanceM = 0.75;

  /// Push and pull while holding a window: its distance changes by this
  /// times the hand's depth change, past a dead band.
  ///
  /// visionOS-style since 2026-11-17: a 10 cm reach change moves the window
  /// 40 cm (gain 4), within [pushMinM] to [pushMaxM] from the head; the reach
  /// (the pinch point's distance from the head, not the world origin) is
  /// smoothed with a one euro at [pushMinCutoffHz]. The window keeps its
  /// size in metres, so it looks bigger as it comes nearer.
  double pushGain = 4.0;
  double pushDeadbandM = 0.02;
  double pushMinM = 0.4;
  double pushMaxM = 6.0;
  double pushMinCutoffHz = 2.0;

  /// 'sight' (from the head through the pinch point, as the wearer sees it)
  /// or 'arm' (from the shoulder through the pinch point in 3D).
  String rayMode = 'sight';

  /// Write the hand frames to hand_logs/ in the files dir.
  bool record = false;

  /// The head tracker's roll sign (flip to -1 if a head tilt turns the
  /// windows the wrong way on the phone).
  double headRollSign = 1.0;

  // Performance. Applied at once by `hands:set`.

  /// The hand model's delegate: 'gpu' or 'cpu' (XNNPACK). Measured on the
  /// S22 Ultra with a hand in view, one hand, hot phone: GPU 35 ms at 18 Hz,
  /// CPU 61 to 72 ms at 11 Hz.
  String handsDelegate = 'gpu';

  /// The landmark model, 'full' or 'lite'.
  String handsModel = 'full';

  /// Hands the model looks for (1 or 2). With 2 and one hand in view the palm
  /// detector runs on every frame looking for the other: 70 to 77 ms against
  /// 35 ms. The two-hand scale needs 2 (`hands:set handsNumHands=2`).
  int handsNumHands = 1;

  /// At most this many hand frames a second (0 = every camera frame).
  double handsMaxHz = 0;

  /// The model input's longest side, px (0 = the camera picture as it is).
  /// 480 since 2026-11-17: my hands are 21
  /// to 53 cm from the camera, 200 to 400 px tall in the 640 x 480 picture,
  /// still more than the landmark model's 224 px crop at 480.
  int handsInputMaxSide = 480;

  /// Build the model's input from the camera planes in one pass into pooled
  /// bitmaps (HandInputKernel); off = the old three-copy path, 50 ms a frame
  /// on the hot phone.
  bool handsFastPrep = true;

  /// The padded input keeps the plain input's size (the picture is scaled
  /// down into its middle, then padded); off = the picture at full size with
  /// the black around it (1152 x 864 for 640 x 480).
  bool handsPadFit = true;

  /// The glass windows' live backdrop blur (off = the tint only).
  bool liveBlur = true;

  /// Preferred refresh rate (0 = sustainable default; runtime caps at 60).
  double refreshHz = 60;

  /// Lower the quality when the phone is hot (the thermal status floor of
  /// the quality ladder, PerfGovernor).
  bool thermalBackoff = true;

  /// The quality ladder (PerfGovernor): live blur, window shadows, web
  /// mipmaps and the hands over the windows give way, in that order, before
  /// the frame rate does. Off holds every feature (the thermal floors stay
  /// with [thermalBackoff]).
  bool qualityLadder = true;

  /// Pins the quality step (0 to 4; -1 = the ladder decides).
  int forceStep = -1;

  /// Android's performance hint sessions for the UI, raster and camera
  /// threads, fed with the measured work durations.
  bool adpf = true;

  /// User preference for sustained performance mode. The thermal governor
  /// also requests it automatically under prolonged load or heat.
  bool sustained = false;

  /// Each window's content widget built once and kept (EyeView.contentOf);
  /// off builds it twice per frame as before.
  bool memoContent = true;

  /// The real hands drawn over the windows (the passthrough inside a mask
  /// built from the landmarks).
  bool occlusion = true;

  /// The mask's finger and palm widths against the hand's own size.
  double occlusionWidth = 1.0;

  // Close hands. Applied at once by `hands:set`.

  /// Black added on each side of the model's input, as a fraction of the
  /// picture: a hand that fills the picture is then 1 / (1 + 2 x pad) of the
  /// input, and a cut hand ends at black, not at the edge.
  double handsPad = 0.4;

  /// 'adaptive' (padded and plain frames in turn while searching; a tracked
  /// hand keeps the input it was found in; padded after a big hand is lost),
  /// 'always' or 'off'.
  String handsPadMode = 'adaptive';

  /// MediaPipe's confidences (its defaults are 0.5): palm detection, hand
  /// presence (below it the tracked hand is dropped and the palm detector
  /// runs again) and tracking (the overlap of this frame's box with the
  /// last; a hand moving toward the camera grows fast).
  double handsMinDetect = 0.4;
  double handsMinPresence = 0.35;
  double handsMinTracking = 0.3;

  /// The hand's own pixels for the mask: MediaPipe's selfie multiclass
  /// segmenter (body skin) on a crop around the hand, inside the landmark
  /// silhouette grown by [occlusionSegGrow]. Off: the silhouette alone.
  ///
  /// Off by default: on the hot phone one segmentation took
  /// 600 to 1,400 ms (`perf.seg_ms` in one test), so every mask was
  /// older than the 150 ms the shell accepts and the silhouette was drawn
  /// anyway, while the model held the GPU the hands and the frame need.
  bool occlusionSegment = false;
  double occlusionSegThreshold = 0.55;
  double occlusionSegGrow = 1.6;

  /// Forward prediction of the mask, ms (-1 = the measured lag).
  int occlusionPredictMs = -1;

  /// The hands in front of the windows under the native compositor:
  /// the mask from the landmarks
  /// and the camera's own colours, drawn in the compositor every display
  /// frame. The defaults are the ones tuned on real hand photographs
  /// (tools/hand_mask/harness.py).
  bool ncOcclusion = true;

  /// Edge softness: how many palm lengths the shape's edge takes from half
  /// to nearly all hand (the logistic's slope is 1 over it).
  double ncOccSoftness = 1 / 12;

  /// Dilation: how far past the landmark shape (palm lengths) the colour may
  /// still add hand.
  double ncOccDilation = 0.30;

  /// Finger and palm widths against the shape's joint radii (1.15 tuned).
  double ncOccWidth = 1.15;

  /// The colour evidence's weight (0: the shape alone) and its threshold
  /// (Mahalanobis squared from the wearer's skin).
  double ncOccColourGain = 0.3;
  double ncOccColourThr = 9.0;

  /// The wrist and forearm a palm length on from the wrist.
  bool ncOccForearm = true;

  /// The fade when a hand is lost, ms; the furthest the landmarks are
  /// carried forward to the shown camera frame, ms.
  double ncOccFadeMs = 150;
  double ncOccMaxLeadMs = 120;

  /// Quality: -1 automatic (steps down when the eye pass with hands runs over
  /// [ncOccBudgetMs] of GPU time), 0 full, 1 no neighbour taps, 2 shape only.
  int ncOccQuality = -1;
  double ncOccBudgetMs = 8.0;

  /// The mask's resolution: computed in the
  /// camera picture at 1/[ncOccScale] of its size (4: 480 x 270 for 1920 x
  /// 1080; 2 is finer and four times the pixels), once per camera or hand
  /// frame, and upsampled per eye pixel, edge-aware when [ncOccEdge].
  int ncOccScale = 4;
  bool ncOccEdge = true;

  // The trained hand models, each behind a Settings > Developer switch, all off by
  // default; with every one off the hands run exactly as before.

  /// "New pinch detector": 'rule' (off, the ratio machine alone), 'fused'
  /// (the pinch classifier or the rule presses; either one's release lets
  /// go), 'tcn' (the classifier presses; its release or the rule's), or
  /// 'shadow' (the rule decides, the classifier is only logged).
  String pinchModel = 'rule';

  /// The classifier's sensitivity, 0 to 1: 0.5 is its trained press
  /// threshold (0.7), 1 presses at 0.5, 0 at 0.9.
  double pinchModelSens = 0.5;

  /// "New hand outline": 'capsule' (off), 'unet' (mask-v2-w8) or 'unet_v1'
  /// (mask-v1 int8), in place of the capsule and colour mask.
  String handMask = 'capsule';

  /// "Close-hand finder": 'palm' (off) or 'palm_then_det' (det-r1 when no
  /// hand has been seen for a few frames; a hand it finds is followed by the
  /// ONNX landmark model until MediaPipe has it).
  String handDetector = 'palm';

  /// "New finger model": 'mediapipe' (off), 'mp_ft_cpu' (lm-mp2 on the CPU)
  /// or 'rtm_npu' (lm-r2 on the NPU; the QNN build only).
  String handModel = 'mediapipe';

  /// What the native hand models take (HandModels.configure in Kotlin).
  Map<String, Object> handModelsConfig() => {
        'pinch': pinchModel,
        'pinchSens': pinchModelSens,
        'mask': handMask,
        'detector': handDetector,
        'landmarks': handModel,
        'minPresence': handsMinPresence,
      };

  /// Any of the trained models' switches on.
  bool get handModelsOn => pinchModel != 'rule' || handMask != 'capsule' || handDetector != 'palm' || handModel != 'mediapipe';

  /// What the compositor's hand mask takes (HandOcclusion.Tun in Kotlin).
  Map<String, Object> ncOcclusionConfig() => {
        'enabled': ncOcclusion,
        'width': ncOccWidth,
        'dilation': ncOccDilation,
        'slope': ncOccSoftness > 1e-3 ? 1 / ncOccSoftness : 1000.0,
        'gain': ncOccColourGain,
        'colour': ncOccColourGain > 0,
        'thr': ncOccColourThr,
        'forearm': ncOccForearm,
        'fadeMs': ncOccFadeMs,
        'maxLeadMs': ncOccMaxLeadMs,
        'quality': ncOccQuality,
        'budgetMs': ncOccBudgetMs,
        'scale': ncOccScale,
        'edge': ncOccEdge,
      };

  Map<String, Object> toJson() => {
        'pinchMode': pinchMode,
        'pinchArmRatio': pinchArmRatio,
        'pinchReleaseScale': pinchReleaseScale,
        'pinchReleaseMarginRatio': pinchReleaseMarginRatio,
        'pinchReleaseMinRatio': pinchReleaseMinRatio,
        'pinchReleaseMaxRatio': pinchReleaseMaxRatio,
        'pinchOpenSpeedRatio': pinchOpenSpeedRatio,
        'pinchOpenRiseRatio': pinchOpenRiseRatio,
        'pinchOnM': pinchOnM,
        'pinchOffM': pinchOffM,
        'pinchOnRatio': pinchOnRatio,
        'pinchOffRatio': pinchOffRatio,
        'closeSpeedMps': closeSpeedMps,
        'confirmFrames': confirmFrames,
        'armOpenMs': armOpenMs,
        'pinchSensitivity': pinchSensitivity,
        'pinchNearStartM': pinchNearStartM,
        'pinchNearFullM': pinchNearFullM,
        'pinchNearBoostRatio': pinchNearBoostRatio,
        'pinchMotion': pinchMotion,
        'pinchMotionDropRatio': pinchMotionDropRatio,
        'pinchMotionSpeedRatio': pinchMotionSpeedRatio,
        'pinchMotionAboveRatio': pinchMotionAboveRatio,
        'pinchDistance': pinchDistance,
        'pinchScale': pinchScale,
        'pinchScaleFrames': pinchScaleFrames,
        'pinchTrace': pinchTrace,
        'minTrackFrames': minTrackFrames,
        'releaseFrames': releaseFrames,
        'releaseFastExtraM': releaseFastExtraM,
        'dropoutHoldMs': dropoutHoldMs,
        'minScore': minScore,
        'minInFrame': minInFrame,
        'rewindMs': rewindMs,
        'pressSlopDeg': pressSlopDeg,
        'rayMinCutoffHz': rayMinCutoffHz,
        'rayBeta': rayBeta,
        'rayFilter': rayFilter,
        'rayDCutoffHz': rayDCutoffHz,
        'depthMinCutoffHz': depthMinCutoffHz,
        'depthBeta': depthBeta,
        'pinchMinCutoffHz': pinchMinCutoffHz,
        'maxPredictMs': maxPredictMs,
        'predictMs': predictMs,
        'handScale': handScale,
        'pokeEnabled': pokeEnabled,
        'pokeHoverM': pokeHoverM,
        'pokePressM': pokePressM,
        'pokeReleaseM': pokeReleaseM,
        'pokeMaxDistanceM': pokeMaxDistanceM,
        'pushEnabled': pushEnabled,
        'pushGain': pushGain,
        'pushDeadbandM': pushDeadbandM,
        'pushMinM': pushMinM,
        'pushMaxM': pushMaxM,
        'pushMinCutoffHz': pushMinCutoffHz,
        'rayMode': rayMode,
        'record': record,
        'headRollSign': headRollSign,
        'handsDelegate': handsDelegate,
        'handsModel': handsModel,
        'handsNumHands': handsNumHands,
        'handsMaxHz': handsMaxHz,
        'handsInputMaxSide': handsInputMaxSide,
        'handsFastPrep': handsFastPrep,
        'handsPadFit': handsPadFit,
        'handsPad': handsPad,
        'handsPadMode': handsPadMode,
        'handsMinDetect': handsMinDetect,
        'handsMinPresence': handsMinPresence,
        'handsMinTracking': handsMinTracking,
        'liveBlur': liveBlur,
        'refreshHz': refreshHz,
        'thermalBackoff': thermalBackoff,
        'qualityLadder': qualityLadder,
        'forceStep': forceStep,
        'adpf': adpf,
        'sustained': sustained,
        'memoContent': memoContent,
        'occlusion': occlusion,
        'occlusionWidth': occlusionWidth,
        'occlusionSegment': occlusionSegment,
        'occlusionSegThreshold': occlusionSegThreshold,
        'occlusionSegGrow': occlusionSegGrow,
        'occlusionPredictMs': occlusionPredictMs,
        'ncOcclusion': ncOcclusion,
        'ncOccSoftness': ncOccSoftness,
        'ncOccDilation': ncOccDilation,
        'ncOccWidth': ncOccWidth,
        'ncOccColourGain': ncOccColourGain,
        'ncOccColourThr': ncOccColourThr,
        'ncOccForearm': ncOccForearm,
        'ncOccFadeMs': ncOccFadeMs,
        'ncOccMaxLeadMs': ncOccMaxLeadMs,
        'ncOccQuality': ncOccQuality,
        'ncOccBudgetMs': ncOccBudgetMs,
        'ncOccScale': ncOccScale,
        'ncOccEdge': ncOccEdge,
        'pinchModel': pinchModel,
        'pinchModelSens': pinchModelSens,
        'handMask': handMask,
        'handDetector': handDetector,
        'handModel': handModel,
      };

  /// Sets one value by name from text; false when the name is unknown or the
  /// value does not parse.
  bool set(String key, String value) {
    final j = toJson();
    final cur = j[key];
    if (cur == null) return false;
    Object? v;
    if (cur is bool) {
      v = value == 'true' || value == '1' || value == 'on';
    } else if (cur is int) {
      v = int.tryParse(value);
    } else if (cur is double) {
      v = double.tryParse(value);
    } else {
      v = value;
    }
    if (v == null) return false;
    j[key] = v;
    // Numbers given for the ray filter are a custom pair.
    if (key == 'rayMinCutoffHz' || key == 'rayBeta') j['rayFilter'] = 'custom';
    apply(j);
    return true;
  }

  void apply(Map<String, Object?> j) {
    double d(String k, double cur) => (j[k] as num?)?.toDouble() ?? cur;
    int i(String k, int cur) => (j[k] as num?)?.toInt() ?? cur;
    final mode = j['pinchMode'] as String?;
    if (mode == 'ratio' || mode == 'metres') pinchMode = mode!;
    pinchArmRatio = d('pinchArmRatio', pinchArmRatio);
    pinchReleaseScale = d('pinchReleaseScale', pinchReleaseScale);
    pinchReleaseMarginRatio = d('pinchReleaseMarginRatio', pinchReleaseMarginRatio);
    pinchReleaseMinRatio = d('pinchReleaseMinRatio', pinchReleaseMinRatio);
    pinchReleaseMaxRatio = d('pinchReleaseMaxRatio', pinchReleaseMaxRatio);
    pinchOpenSpeedRatio = d('pinchOpenSpeedRatio', pinchOpenSpeedRatio);
    pinchOpenRiseRatio = d('pinchOpenRiseRatio', pinchOpenRiseRatio);
    pinchOnM = d('pinchOnM', pinchOnM);
    pinchOffM = d('pinchOffM', pinchOffM);
    pinchOnRatio = d('pinchOnRatio', pinchOnRatio);
    pinchOffRatio = d('pinchOffRatio', pinchOffRatio);
    closeSpeedMps = d('closeSpeedMps', closeSpeedMps);
    confirmFrames = i('confirmFrames', confirmFrames);
    armOpenMs = i('armOpenMs', armOpenMs);
    final sens = j['pinchSensitivity'] as String?;
    if (sens == 'normal' || sens == 'high') pinchSensitivity = sens!;
    pinchNearStartM = d('pinchNearStartM', pinchNearStartM);
    pinchNearFullM = d('pinchNearFullM', pinchNearFullM);
    pinchNearBoostRatio = d('pinchNearBoostRatio', pinchNearBoostRatio);
    pinchMotion = j['pinchMotion'] as bool? ?? pinchMotion;
    pinchMotionDropRatio = d('pinchMotionDropRatio', pinchMotionDropRatio);
    pinchMotionSpeedRatio = d('pinchMotionSpeedRatio', pinchMotionSpeedRatio);
    pinchMotionAboveRatio = d('pinchMotionAboveRatio', pinchMotionAboveRatio);
    final pd = j['pinchDistance'] as String?;
    if (pd == 'max' || pd == '3d') pinchDistance = pd!;
    final ps = j['pinchScale'] as String?;
    if (ps == 'palm' || ps == 'bones') pinchScale = ps!;
    pinchScaleFrames = i('pinchScaleFrames', pinchScaleFrames).clamp(1, 30).toInt();
    pinchTrace = j['pinchTrace'] as bool? ?? pinchTrace;
    minTrackFrames = i('minTrackFrames', minTrackFrames);
    releaseFrames = i('releaseFrames', releaseFrames);
    releaseFastExtraM = d('releaseFastExtraM', releaseFastExtraM);
    dropoutHoldMs = i('dropoutHoldMs', dropoutHoldMs);
    minScore = d('minScore', minScore);
    minInFrame = d('minInFrame', minInFrame);
    rewindMs = i('rewindMs', rewindMs);
    pressSlopDeg = d('pressSlopDeg', pressSlopDeg);
    rayMinCutoffHz = d('rayMinCutoffHz', rayMinCutoffHz);
    rayBeta = d('rayBeta', rayBeta);
    final filter = j['rayFilter'] as String?;
    if (filter == 'new' || filter == 'previous' || filter == 'custom') {
      rayFilter = filter!;
    } else if (j.containsKey('rayMinCutoffHz') || j.containsKey('rayBeta')) {
      // A hands_tunables.json from before the choice existed: the old
      // defaults (1.4 Hz, 0.035) were no choice, so it gets the new pair;
      // other numbers were set on purpose and stay.
      rayFilter = rayMinCutoffHz == rayMinCutoffPrevious && rayBeta == rayBetaPrevious ? 'new' : 'custom';
    }
    if (rayFilter == 'new') {
      rayMinCutoffHz = rayMinCutoffDefault;
      rayBeta = rayBetaDefault;
    } else if (rayFilter == 'previous') {
      rayMinCutoffHz = rayMinCutoffPrevious;
      rayBeta = rayBetaPrevious;
    }
    rayDCutoffHz = d('rayDCutoffHz', rayDCutoffHz);
    depthMinCutoffHz = d('depthMinCutoffHz', depthMinCutoffHz);
    depthBeta = d('depthBeta', depthBeta);
    pinchMinCutoffHz = d('pinchMinCutoffHz', pinchMinCutoffHz);
    maxPredictMs = i('maxPredictMs', maxPredictMs);
    predictMs = i('predictMs', predictMs);
    handScale = d('handScale', handScale);
    pokeEnabled = j['pokeEnabled'] as bool? ?? pokeEnabled;
    pokeHoverM = d('pokeHoverM', pokeHoverM);
    pokePressM = d('pokePressM', pokePressM);
    pokeReleaseM = d('pokeReleaseM', pokeReleaseM);
    pokeMaxDistanceM = d('pokeMaxDistanceM', pokeMaxDistanceM);
    pushEnabled = j['pushEnabled'] as bool? ?? pushEnabled;
    pushGain = d('pushGain', pushGain);
    pushDeadbandM = d('pushDeadbandM', pushDeadbandM);
    pushMinM = d('pushMinM', pushMinM);
    pushMaxM = d('pushMaxM', pushMaxM);
    pushMinCutoffHz = d('pushMinCutoffHz', pushMinCutoffHz);
    rayMode = j['rayMode'] as String? ?? rayMode;
    record = j['record'] as bool? ?? record;
    headRollSign = d('headRollSign', headRollSign);
    handsDelegate = j['handsDelegate'] as String? ?? handsDelegate;
    final model = j['handsModel'] as String?;
    if (model == 'full' || model == 'lite') handsModel = model!;
    handsNumHands = i('handsNumHands', handsNumHands);
    handsMaxHz = d('handsMaxHz', handsMaxHz);
    handsInputMaxSide = i('handsInputMaxSide', handsInputMaxSide);
    handsFastPrep = j['handsFastPrep'] as bool? ?? handsFastPrep;
    handsPadFit = j['handsPadFit'] as bool? ?? handsPadFit;
    handsPad = d('handsPad', handsPad).clamp(0.0, 1.0).toDouble();
    final pm = j['handsPadMode'] as String?;
    if (pm == 'adaptive' || pm == 'always' || pm == 'off') handsPadMode = pm!;
    handsMinDetect = d('handsMinDetect', handsMinDetect);
    handsMinPresence = d('handsMinPresence', handsMinPresence);
    handsMinTracking = d('handsMinTracking', handsMinTracking);
    liveBlur = j['liveBlur'] as bool? ?? liveBlur;
    refreshHz = d('refreshHz', refreshHz);
    thermalBackoff = j['thermalBackoff'] as bool? ?? thermalBackoff;
    qualityLadder = j['qualityLadder'] as bool? ?? qualityLadder;
    forceStep = i('forceStep', forceStep);
    adpf = j['adpf'] as bool? ?? adpf;
    sustained = j['sustained'] as bool? ?? sustained;
    memoContent = j['memoContent'] as bool? ?? memoContent;
    occlusion = j['occlusion'] as bool? ?? occlusion;
    occlusionWidth = d('occlusionWidth', occlusionWidth);
    occlusionSegment = j['occlusionSegment'] as bool? ?? occlusionSegment;
    occlusionSegThreshold = d('occlusionSegThreshold', occlusionSegThreshold);
    occlusionSegGrow = d('occlusionSegGrow', occlusionSegGrow);
    occlusionPredictMs = i('occlusionPredictMs', occlusionPredictMs);
    ncOcclusion = j['ncOcclusion'] as bool? ?? ncOcclusion;
    ncOccSoftness = d('ncOccSoftness', ncOccSoftness).clamp(0.0, 1.0).toDouble();
    ncOccDilation = d('ncOccDilation', ncOccDilation).clamp(0.0, 1.5).toDouble();
    ncOccWidth = d('ncOccWidth', ncOccWidth).clamp(0.5, 2.0).toDouble();
    ncOccColourGain = d('ncOccColourGain', ncOccColourGain).clamp(0.0, 5.0).toDouble();
    ncOccColourThr = d('ncOccColourThr', ncOccColourThr).clamp(1.0, 50.0).toDouble();
    ncOccForearm = j['ncOccForearm'] as bool? ?? ncOccForearm;
    ncOccFadeMs = d('ncOccFadeMs', ncOccFadeMs).clamp(0.0, 1000.0).toDouble();
    ncOccMaxLeadMs = d('ncOccMaxLeadMs', ncOccMaxLeadMs).clamp(0.0, 300.0).toDouble();
    ncOccQuality = i('ncOccQuality', ncOccQuality).clamp(-1, 2).toInt();
    ncOccBudgetMs = d('ncOccBudgetMs', ncOccBudgetMs).clamp(1.0, 16.0).toDouble();
    ncOccScale = i('ncOccScale', ncOccScale).clamp(1, 8).toInt();
    ncOccEdge = j['ncOccEdge'] as bool? ?? ncOccEdge;
    final pm2 = j['pinchModel'] as String?;
    if (pm2 == 'rule' || pm2 == 'fused' || pm2 == 'tcn' || pm2 == 'shadow') pinchModel = pm2!;
    pinchModelSens = d('pinchModelSens', pinchModelSens).clamp(0.0, 1.0).toDouble();
    final hm = j['handMask'] as String?;
    if (hm == 'capsule' || hm == 'unet' || hm == 'unet_v1') handMask = hm!;
    final hd = j['handDetector'] as String?;
    if (hd == 'palm' || hd == 'palm_then_det') handDetector = hd!;
    final hmo = j['handModel'] as String?;
    if (hmo == 'mediapipe' || hmo == 'mp_ft_cpu' || hmo == 'rtm_npu') handModel = hmo!;
  }

  Future<void> load(Directory dir) async {
    try {
      final f = File('${dir.path}/hands_tunables.json');
      if (await f.exists()) apply(jsonDecode(await f.readAsString()) as Map<String, Object?>);
    } catch (_) {}
  }

  Future<void> save(Directory dir) async {
    try {
      await dir.create(recursive: true);
      await File('${dir.path}/hands_tunables.json').writeAsString(const JsonEncoder.withIndent('  ').convert(toJson()));
    } catch (_) {}
  }
}
