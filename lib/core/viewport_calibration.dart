import 'dart:math' as math;

/// Undistorted eye-pixel extents from its optical axis; y increases downward.
typedef EyeRayBounds = ({double left, double top, double right, double bottom});

/// The shared normalized top-down basis, never a viewer lens profile.
/// Tokens and timestamps are decimal strings on the bridge, so web/logging
/// code never has to round an elapsedRealtimeNs through a double.
final class ViewportCalibration {
  const ViewportCalibration._(
    this.epoch,
    this.revision,
    this.displayRotation,
    this.width,
    this.height,
    this.xSlope,
    this.ySlope,
    this.xCenter,
    this.yCenter,
  );

  final int epoch, revision, displayRotation, width, height;
  final double xSlope, ySlope, xCenter, yCenter;

  static CameraStamp? decodeStamp(Object? raw) {
    if (raw is! Map || raw['source'] != 'arcore-rear-upright') return null;
    int? positive(String key) {
      final value = raw[key];
      if (value is! String || !RegExp(r'^[0-9]{1,18}$').hasMatch(value)) return null;
      final number = int.tryParse(value);
      return number != null && number > 0 ? number : null;
    }
    final epoch = positive('epoch'), revision = positive('revision'), timestampNs = positive('captureNs');
    return epoch != null && revision != null && timestampNs != null
      ? (epoch: epoch, revision: revision, timestampNs: timestampNs)
      : null;
  }

  static ViewportCalibration? decode(Object? raw) {
    if (raw is! Map || raw['source'] != 'arcore-rear-upright') return null;
    int? exact(String key) {
      final v = raw[key];
      return v is String && RegExp(r'^[0-9]{1,18}$').hasMatch(v)
          ? int.tryParse(v)
          : null;
    }

    double? scalar(String key) {
      final v = raw[key];
      return v is num && v.isFinite ? v.toDouble() : null;
    }

    final epoch = exact('epoch'), revision = exact('revision');
    final rotation = exact('rotation'),
        width = exact('width'),
        height = exact('height');
    final sx = scalar('xSlope'),
        sy = scalar('ySlope'),
        cx = scalar('xCenter'),
        cy = scalar('yCenter');
    if (epoch == null ||
        epoch <= 0 ||
        revision == null ||
        revision <= 0 ||
        rotation == null ||
        rotation > 3 ||
        width == null ||
        width < 2 ||
        width > 8192 ||
        height == null ||
        height < 2 ||
        height > 8192 ||
        sx == null ||
        sx < .025 ||
        sx > 50 ||
        sy == null ||
        sy < .025 ||
        sy > 50 ||
        cx == null ||
        cx <= 0 ||
        cx >= 1 ||
        cy == null ||
        cy <= 0 ||
        cy >= 1) {
      return null;
    }
    return ViewportCalibration._(
      epoch,
      revision,
      rotation,
      width,
      height,
      sx,
      sy,
      cx,
      cy,
    );
  }

  /// Smallest common focal that puts the two eyes' requested rays into this
  /// camera's calibrated texture. Does not create any new camera pixels.
  /// A limit rather than a clamp lets callers reject excessive scale changes.
  double? coveringFocal(
    Iterable<EyeRayBounds> bounds, {
    required double maximum,
    double minimum = 0,
    double uvInset = 1e-6,
  }) {
    if (![maximum, minimum, uvInset].every((v) => v.isFinite) ||
        maximum <= 0 || minimum < 0 || minimum > maximum ||
        uvInset < 0 ||
        uvInset >= math.min(math.min(xCenter, 1-xCenter), math.min(yCenter, 1-yCenter))) {
      return null;
    }
    var focal = minimum;
    var count = 0;
    for (final b in bounds) {
      if (![b.left, b.top, b.right, b.bottom].every((v) => v.isFinite) ||
          b.left >= 0 || b.top >= 0 || b.right <= 0 || b.bottom <= 0) {
        return null;
      }
      count++;
      for (final candidate in [
        -b.left*xSlope/(xCenter-uvInset),
        b.right*xSlope/(1-xCenter-uvInset),
        -b.top*ySlope/(yCenter-uvInset),
        b.bottom*ySlope/(1-yCenter-uvInset),
      ]) {
        focal = math.max(focal, candidate);
      }
    }
    return count > 0 && focal.isFinite && focal > 0 && focal <= maximum
        ? focal : null;
  }

  ({double fx, double fy, double cx, double cy}) get imageK => (
    fx: xSlope * width,
    fy: ySlope * height,
    cx: xCenter * width,
    cy: yCenter * height,
  );

  (double, double)? textureUv(double tx, double ty) {
    final u = xCenter + xSlope * tx;
    final v = yCenter - ySlope * ty;
    if (!u.isFinite || !v.isFinite || u < 0 || u > 1 || v < 0 || v > 1) {
      return null;
    }
    return (u, v);
  }

  (double, double)? tangent(double u, double v) {
    if (!u.isFinite || !v.isFinite || u < 0 || u > 1 || v < 0 || v > 1) {
      return null;
    }
    return ((u - xCenter) / xSlope, (yCenter - v) / ySlope);
  }

  // Preserve the left and right virtual eye offset. Do not change the eye's
  // focal scale, lens correction, head pose, or any virtual window dimensions.
  ({double left, double top, double width, double height})? eyeRect(
    double axisX,
    double axisY,
    double focal,
    double centerTan,
  ) {
    if (![axisX, axisY, focal, centerTan].every((x) => x.isFinite) ||
        focal <= 0) {
      return null;
    }
    final w = focal / xSlope, h = focal / ySlope;
    final l = axisX + centerTan * focal - xCenter * w, t = axisY - yCenter * h;
    return [w, h, l, t].every((v) => v.isFinite)
        ? (left: l, top: t, width: w, height: h)
        : null;
  }

  (double, double) get angleDegrees => (
    180 /
        math.pi *
        (math.atan(xCenter / xSlope) + math.atan((1 - xCenter) / xSlope)),
    180 /
        math.pi *
        (math.atan(yCenter / ySlope) + math.atan((1 - yCenter) / ySlope)),
  );
}

typedef BasisRevision = ({int epoch, int revision});
typedef CameraStamp = ({int epoch, int revision, int timestampNs});

/// Two-phase client-side gate. A new source is not usable until the intended
/// geometry was acknowledged by its actual presenter and the hand input has
/// adopted the same basis. Geometry handoff drops interactions, never guesses
/// based on arrival time, dimensions, phone name, or near-equal fields.
final class CalibrationGate {
  BasisRevision? _offered, _scene, _hands;
  CameraStamp? _presented;
  int _retiredEpoch = 0;

  void invalidate() {
    if (_offered != null) _retiredEpoch = _offered!.epoch;
    _offered = _scene = _hands = null;
    _presented = null;
  }

  bool offer(ViewportCalibration c) {
    if (c.epoch <= _retiredEpoch) return false;
    final current = _offered;
    final next = (epoch: c.epoch, revision: c.revision);
    if (current != null) {
      if (next == current) return true;
      if (c.epoch < current.epoch ||
          (c.epoch == current.epoch && c.revision < current.revision)) {
        return false;
      }
    }
    _offered = next;
    _presented = null;
    _scene = _hands = null;
    return true;
  }

  bool acknowledgeScene(BasisRevision wanted) {
    if (wanted != _offered) return false;
    _scene = wanted;
    return true;
  }

  bool acknowledgeHands(BasisRevision wanted) {
    if (wanted != _offered) return false;
    _hands = wanted;
    return true;
  }

  bool presented(CameraStamp stamp) {
    if ((epoch: stamp.epoch, revision: stamp.revision) != _offered ||
        stamp.timestampNs <= (_presented?.timestampNs ?? 0)) {
      return false;
    }
    _presented = stamp;
    return true;
  }

  bool permitsInteraction(
    CameraStamp input,
    int nowNs, {
    int ageLimitNs = 250000000,
  }) {
    final current = _offered, last = _presented;
    if (current == null ||
        last == null ||
        _scene != current ||
        _hands != current ||
        current != (epoch: input.epoch, revision: input.revision) ||
        input.timestampNs <= 0 ||
        ageLimitNs < 0 ||
        nowNs < last.timestampNs ||
        nowNs < input.timestampNs ||
        nowNs - last.timestampNs > ageLimitNs ||
        nowNs - input.timestampNs > ageLimitNs) {
      return false;
    }
    return true;
  }
}
