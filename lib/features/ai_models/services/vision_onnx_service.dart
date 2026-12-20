import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;

/// Runs vision ONNX models using the ONNX Runtime shared library that is
/// already bundled by the `sherpa_onnx` plugin.
///
/// No second `libonnxruntime.so` is added to the APK, so there is no duplicate
/// JNI/symbol conflict with the sherpa speech runtime. Everything runs inside
/// a worker isolate because the ORT C API is synchronous.
class VisionOnnxService {
  VisionOnnxService._();

  static final VisionOnnxService instance = VisionOnnxService._();

  /// Removes the background from [inputBytes] using the U2-Net Lite model at
  /// [modelPath] and returns the resulting transparent PNG bytes.
  Future<Uint8List> removeBackground(
    Uint8List inputBytes,
    String modelPath,
  ) {
    return Isolate.run(
      () => _removeBackgroundSync(inputBytes, modelPath),
      debugName: 'vision-onnx-remove-bg',
    );
  }
}

// ---------------------------------------------------------------------------
// ONNX Runtime C API (v1.17.1) native and Dart signatures.
//
// The OrtApi struct is a flat vtable of function pointers; the indices below
// were verified against onnxruntime_c_api.h shipped with ORT 1.17.1.
// ---------------------------------------------------------------------------

typedef _NativeGetApi = Pointer<Void> Function(Uint32);
typedef _DartGetApi = Pointer<Void> Function(int);

typedef _NativeGetErrorMessage = Pointer<Utf8> Function(Pointer<Void>);
typedef _DartGetErrorMessage = Pointer<Utf8> Function(Pointer<Void>);

typedef _NativeCreateEnv = Pointer<Void> Function(
  Int32,
  Pointer<Utf8>,
  Pointer<Pointer<Void>>,
);
typedef _DartCreateEnv = Pointer<Void> Function(
  int,
  Pointer<Utf8>,
  Pointer<Pointer<Void>>,
);

typedef _NativeCreateSessionOptions = Pointer<Void> Function(
  Pointer<Pointer<Void>>,
);
typedef _DartCreateSessionOptions = Pointer<Void> Function(
  Pointer<Pointer<Void>>,
);

typedef _NativeSetGraphOptimization = Pointer<Void> Function(
  Pointer<Void>,
  Int32,
);
typedef _DartSetGraphOptimization = Pointer<Void> Function(
  Pointer<Void>,
  int,
);

typedef _NativeSetIntraOpThreads = Pointer<Void> Function(Pointer<Void>, Int32);
typedef _DartSetIntraOpThreads = Pointer<Void> Function(Pointer<Void>, int);

typedef _NativeCreateSession = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);
typedef _DartCreateSession = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);

typedef _NativeCreateCpuMemoryInfo = Pointer<Void> Function(
  Int32,
  Int32,
  Pointer<Pointer<Void>>,
);
typedef _DartCreateCpuMemoryInfo = Pointer<Void> Function(
  int,
  int,
  Pointer<Pointer<Void>>,
);

typedef _NativeCreateTensor = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Void>,
  IntPtr,
  Pointer<Int64>,
  IntPtr,
  Int32,
  Pointer<Pointer<Void>>,
);
typedef _DartCreateTensor = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<Int64>,
  int,
  int,
  Pointer<Pointer<Void>>,
);

typedef _NativeGetTensorMutableData = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);
typedef _DartGetTensorMutableData = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);

typedef _NativeGetTensorTypeAndShape = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);
typedef _DartGetTensorTypeAndShape = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);

typedef _NativeGetDimensionsCount = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<IntPtr>,
);
typedef _DartGetDimensionsCount = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<IntPtr>,
);

typedef _NativeGetDimensions = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Int64>,
  IntPtr,
);
typedef _DartGetDimensions = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Int64>,
  int,
);

typedef _NativeGetTensorShapeElementCount = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<IntPtr>,
);
typedef _DartGetTensorShapeElementCount = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<IntPtr>,
);

typedef _NativeGetAllocator = Pointer<Void> Function(
  Pointer<Pointer<Void>>,
);
typedef _DartGetAllocator = Pointer<Void> Function(
  Pointer<Pointer<Void>>,
);

typedef _NativeAllocatorFree = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Void>,
);
typedef _DartAllocatorFree = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Void>,
);

typedef _NativeGetOutputCount = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<IntPtr>,
);
typedef _DartGetOutputCount = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<IntPtr>,
);

typedef _NativeGetOutputName = Pointer<Void> Function(
  Pointer<Void>,
  IntPtr,
  Pointer<Void>,
  Pointer<Pointer<Utf8>>,
);
typedef _DartGetOutputName = Pointer<Void> Function(
  Pointer<Void>,
  int,
  Pointer<Void>,
  Pointer<Pointer<Utf8>>,
);

typedef _NativeRun = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Pointer<Utf8>>,
  Pointer<Pointer<Void>>,
  IntPtr,
  Pointer<Pointer<Utf8>>,
  IntPtr,
  Pointer<Pointer<Void>>,
);
typedef _DartRun = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Pointer<Utf8>>,
  Pointer<Pointer<Void>>,
  int,
  Pointer<Pointer<Utf8>>,
  int,
  Pointer<Pointer<Void>>,
);

typedef _NativeRelease = Void Function(Pointer<Void>);
typedef _DartRelease = void Function(Pointer<Void>);

class _Ort {
  _Ort() {
    final lib = DynamicLibrary.open('libonnxruntime.so');
    final getApiBase = lib
        .lookup<NativeFunction<Pointer<Void> Function()>>('OrtGetApiBase')
        .asFunction<Pointer<Void> Function()>();
    final base = getApiBase();
    if (base == nullptr) {
      throw StateError('OrtGetApiBase returned null');
    }
    final getApi = base
        .cast<Pointer<NativeFunction<_NativeGetApi>>>()
        .value
        .asFunction<_DartGetApi>();
    _api = getApi(17); // ORT_API_VERSION for ONNX Runtime 1.17.1.
    if (_api == nullptr) {
      throw StateError('ONNX Runtime API v17 is not available');
    }
  }

  late final Pointer<Void> _api;

  Pointer<NativeFunction<N>> _slot<N extends Function>(int index) {
    final slot =
        (_api.cast<Pointer<NativeFunction<N>>>() + index).value;
    if (slot == nullptr) {
      throw StateError('ONNX Runtime API function $index is missing');
    }
    return slot;
  }

  late final _DartGetErrorMessage getErrorMessage =
      _slot<_NativeGetErrorMessage>(2).asFunction<_DartGetErrorMessage>();

  void _check(Pointer<Void> status, String what) {
    if (status == nullptr) return;
    String message = what;
    try {
      final msg = getErrorMessage(status);
      if (msg != nullptr) message = '$what: ${msg.toDartString()}';
    } catch (_) {
      // Keep the generic message if the error string cannot be read.
    }
    releaseStatus(status);
    throw StateError(message);
  }

  late final _DartCreateEnv createEnv =
      _slot<_NativeCreateEnv>(3).asFunction<_DartCreateEnv>();
  late final _DartCreateSession createSession =
      _slot<_NativeCreateSession>(7).asFunction<_DartCreateSession>();
  late final _DartRun run =
      _slot<_NativeRun>(9).asFunction<_DartRun>();
  late final _DartCreateSessionOptions createSessionOptions =
      _slot<_NativeCreateSessionOptions>(10)
          .asFunction<_DartCreateSessionOptions>();
  late final _DartSetGraphOptimization setGraphOptimization =
      _slot<_NativeSetGraphOptimization>(23)
          .asFunction<_DartSetGraphOptimization>();
  late final _DartSetIntraOpThreads setIntraOpThreads =
      _slot<_NativeSetIntraOpThreads>(24).asFunction<_DartSetIntraOpThreads>();
  late final _DartGetOutputCount getOutputCount =
      _slot<_NativeGetOutputCount>(31).asFunction<_DartGetOutputCount>();
  late final _DartGetOutputName getOutputName =
      _slot<_NativeGetOutputName>(37).asFunction<_DartGetOutputName>();
  late final _DartCreateTensor createTensor =
      _slot<_NativeCreateTensor>(49).asFunction<_DartCreateTensor>();
  late final _DartGetTensorMutableData getTensorMutableData =
      _slot<_NativeGetTensorMutableData>(51)
          .asFunction<_DartGetTensorMutableData>();
  late final _DartGetDimensionsCount getDimensionsCount =
      _slot<_NativeGetDimensionsCount>(61)
          .asFunction<_DartGetDimensionsCount>();
  late final _DartGetDimensions getDimensions =
      _slot<_NativeGetDimensions>(62).asFunction<_DartGetDimensions>();
  late final _DartGetTensorShapeElementCount getTensorShapeElementCount =
      _slot<_NativeGetTensorShapeElementCount>(64)
          .asFunction<_DartGetTensorShapeElementCount>();
  late final _DartGetTensorTypeAndShape getTensorTypeAndShape =
      _slot<_NativeGetTensorTypeAndShape>(65)
          .asFunction<_DartGetTensorTypeAndShape>();
  late final _DartCreateCpuMemoryInfo createCpuMemoryInfo =
      _slot<_NativeCreateCpuMemoryInfo>(69)
          .asFunction<_DartCreateCpuMemoryInfo>();
  late final _DartAllocatorFree allocatorFree =
      _slot<_NativeAllocatorFree>(76).asFunction<_DartAllocatorFree>();
  late final _DartGetAllocator getAllocator =
      _slot<_NativeGetAllocator>(78).asFunction<_DartGetAllocator>();
  late final _DartRelease releaseEnv =
      _slot<_NativeRelease>(92).asFunction<_DartRelease>();
  late final _DartRelease releaseStatus =
      _slot<_NativeRelease>(93).asFunction<_DartRelease>();
  late final _DartRelease releaseMemoryInfo =
      _slot<_NativeRelease>(94).asFunction<_DartRelease>();
  late final _DartRelease releaseSession =
      _slot<_NativeRelease>(95).asFunction<_DartRelease>();
  late final _DartRelease releaseValue =
      _slot<_NativeRelease>(96).asFunction<_DartRelease>();
  late final _DartRelease releaseShapeInfo =
      _slot<_NativeRelease>(99).asFunction<_DartRelease>();
  late final _DartRelease releaseSessionOptions =
      _slot<_NativeRelease>(100).asFunction<_DartRelease>();
}

_Ort? _ort;

_Ort get _ortApi => _ort ??= _Ort();

const int _kSize = 320;
const int _kChannels = 3;
const int _kMaxOutputDim = 1280;
const List<double> _mean = [0.485, 0.456, 0.406];
const List<double> _std = [0.229, 0.224, 0.225];

Uint8List _removeBackgroundSync(Uint8List bytes, String modelPath) {
  final rawDecoded = img.decodeImage(bytes);
  if (rawDecoded == null) {
    throw StateError('Could not decode the input image');
  }
  // Cap large camera photos to avoid OOM when building the RGBA output PNG.
  final decoded = (rawDecoded.width > _kMaxOutputDim ||
          rawDecoded.height > _kMaxOutputDim)
      ? img.copyResize(
          rawDecoded,
          width: rawDecoded.width >= rawDecoded.height ? _kMaxOutputDim : null,
          height: rawDecoded.height > rawDecoded.width ? _kMaxOutputDim : null,
          interpolation: img.Interpolation.linear,
        )
      : rawDecoded;

  final resized = img.copyResize(
    decoded,
    width: _kSize,
    height: _kSize,
    interpolation: img.Interpolation.linear,
  );

  final ort = _ortApi;
  final inputCount = _kChannels * _kSize * _kSize;
  final inputData = calloc<Float>(inputCount);
  final shape = calloc<Int64>(4);
  final inputNames = calloc<Pointer<Utf8>>(1);
  final inputValues = calloc<Pointer<Void>>(1);
  final handle = calloc<Pointer<Void>>();
  final outCount = calloc<IntPtr>();
  final dimCount = calloc<IntPtr>();
  final shapeInfoPtr = calloc<Pointer<Void>>(1);
  final dataPtr = calloc<Pointer<Void>>(1);

  Pointer<Void> env = nullptr;
  Pointer<Void> options = nullptr;
  Pointer<Void> session = nullptr;
  Pointer<Void> memoryInfo = nullptr;
  Pointer<Void> inputTensor = nullptr;
  Pointer<Utf8>? inputName;
  Pointer<Void> allocator = nullptr;
  final List<Pointer<Void>> outputs = [];
  final List<Pointer<Void>> shapeInfos = [];
  final List<Pointer<Utf8>> outputNames = [];
  Pointer<Pointer<Utf8>> outputNamesPtr = nullptr;

  try {
    ort._check(
      ort.getAllocator(handle),
      'Could not get the default ONNX Runtime allocator',
    );
    allocator = handle.value;
    if (allocator == nullptr) {
      throw StateError('ONNX Runtime default allocator is null');
    }

    // NCHW float input, normalized with the ImageNet statistics used by rembg.
    shape[0] = 1;
    shape[1] = _kChannels;
    shape[2] = _kSize;
    shape[3] = _kSize;
    for (var y = 0; y < _kSize; y++) {
      for (var x = 0; x < _kSize; x++) {
        final p = resized.getPixel(x, y);
        final r = (p.r / 255 - _mean[0]) / _std[0];
        final g = (p.g / 255 - _mean[1]) / _std[1];
        final b = (p.b / 255 - _mean[2]) / _std[2];
        final plane = y * _kSize + x;
        inputData[plane] = r;
        inputData[_kSize * _kSize + plane] = g;
        inputData[2 * _kSize * _kSize + plane] = b;
      }
    }

    final logId = 'SlideUpVision'.toNativeUtf8();
    try {
      ort._check(
        ort.createEnv(3, logId, handle), // ORT_LOGGING_LEVEL_ERROR
        'Could not create ONNX Runtime environment',
      );
    } finally {
      calloc.free(logId);
    }
    env = handle.value;
    if (env == nullptr) throw StateError('ONNX Runtime environment is null');

    ort._check(
      ort.createSessionOptions(handle),
      'Could not create session options',
    );
    options = handle.value;

    ort._check(
      ort.setGraphOptimization(options, 1), // ORT_ENABLE_BASIC
      'Could not set graph optimization level',
    );
    ort._check(
      ort.setIntraOpThreads(options, 2),
      'Could not set intra-op thread count',
    );

    final modelPathUtf8 = modelPath.toNativeUtf8();
    try {
      ort._check(
        ort.createSession(env, modelPathUtf8, options, handle),
        'Could not load the background-removal model',
      );
    } finally {
      calloc.free(modelPathUtf8);
    }
    session = handle.value;
    if (session == nullptr) {
      throw StateError('The background-removal model could not be loaded');
    }

    ort._check(
      ort.createCpuMemoryInfo(0, 0, handle),
      'Could not create CPU memory info',
    ); // OrtDeviceAllocator, OrtMemTypeDefault
    memoryInfo = handle.value;

    ort._check(
      ort.createTensor(
        memoryInfo,
        inputData.cast<Void>(),
        inputCount * sizeOf<Float>(),
        shape,
        4,
        1, // ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT
        handle,
      ),
      'Could not create the input tensor',
    );
    inputTensor = handle.value;

    inputName = 'input.1'.toNativeUtf8();
    inputNames[0] = inputName;
    inputValues[0] = inputTensor;

    ort._check(
      ort.getOutputCount(session, outCount),
      'Could not read the model output count',
    );
    final count = outCount.value;
    if (count < 1) throw StateError('The model produced no outputs');

    outputNamesPtr = calloc<Pointer<Utf8>>(count);
    for (var i = 0; i < count; i++) {
      ort._check(
        ort.getOutputName(session, i, allocator, outputNamesPtr + i),
        'Could not read an output name',
      );
      outputNames.add((outputNamesPtr + i).value);
    }

    final outputValuesRaw = calloc<Pointer<Void>>(count);
    try {
      ort._check(
        ort.run(
          session,
          nullptr,
          inputNames,
          inputValues,
          1,
          outputNamesPtr,
          count,
          outputValuesRaw,
        ),
        'Background removal inference failed',
      );
      for (var i = 0; i < count; i++) {
        outputs.add(outputValuesRaw[i]);
      }
    } finally {
      calloc.free(outputValuesRaw);
    }

    Pointer<Void>? mask;
    for (final value in outputs) {
      ort._check(
        ort.getTensorTypeAndShape(value, shapeInfoPtr),
        'Could not read an output shape',
      );
      final info = shapeInfoPtr.value;
      if (info == nullptr) continue;
      shapeInfos.add(info);
      ort._check(
        ort.getDimensionsCount(info, dimCount),
        'Could not read output dimensions',
      );
      if (dimCount.value != 4) continue;
      final dims = calloc<Int64>(dimCount.value);
      try {
        ort._check(
          ort.getDimensions(info, dims, dimCount.value),
          'Could not read output dimensions',
        );
        if (dims[0] == 1 &&
            dims[1] == 1 &&
            dims[2] == _kSize &&
            dims[3] == _kSize) {
          mask = value;
        }
      } finally {
        calloc.free(dims);
      }
    }
    if (mask == null) {
      throw StateError('The model did not return a 320x320 mask');
    }

    ort._check(
      ort.getTensorMutableData(mask, dataPtr),
      'Could not access the output mask',
    );
    final maskPtr = dataPtr.value.cast<Float>();

    var min = double.infinity;
    var max = -double.infinity;
    for (var i = 0; i < _kSize * _kSize; i++) {
      final v = maskPtr[i];
      if (v < min) min = v;
      if (v > max) max = v;
    }
    final range = max - min;

    final result = img.Image(
      width: decoded.width,
      height: decoded.height,
      numChannels: 4,
    );
    final yScale =
        decoded.height > 1 ? (_kSize - 1) / (decoded.height - 1) : 0.0;
    final xScale =
        decoded.width > 1 ? (_kSize - 1) / (decoded.width - 1) : 0.0;
    for (var y = 0; y < decoded.height; y++) {
      final my = y * yScale;
      final y0 = my.floor();
      final y1 = (y0 + 1).clamp(0, _kSize - 1);
      final fy = my - y0;
      for (var x = 0; x < decoded.width; x++) {
        final mx = x * xScale;
        final x0 = mx.floor();
        final x1 = (x0 + 1).clamp(0, _kSize - 1);
        final fx = mx - x0;
        final v00 = maskPtr[y0 * _kSize + x0];
        final v10 = maskPtr[y0 * _kSize + x1];
        final v01 = maskPtr[y1 * _kSize + x0];
        final v11 = maskPtr[y1 * _kSize + x1];
        final v = (v00 * (1 - fx) + v10 * fx) * (1 - fy) +
            (v01 * (1 - fx) + v11 * fx) * fy;
        final normalized =
            range > 1e-6 ? ((v - min) / range).clamp(0.0, 1.0) : 1.0;
        final p = decoded.getPixel(x, y);
        result.setPixelRgba(
          x,
          y,
          p.r,
          p.g,
          p.b,
          (normalized * p.a).round().clamp(0, 255),
        );
      }
    }

    final encoded = img.encodePng(result);
    return Uint8List.fromList(encoded);
  } finally {
    for (final info in shapeInfos) {
      ort.releaseShapeInfo(info);
    }
    for (final value in outputs) {
      ort.releaseValue(value);
    }
    if (allocator != nullptr) {
      for (final name in outputNames) {
        // Names returned by SessionGetOutputName are allocated by ORT.
        final status = ort.allocatorFree(allocator, name.cast<Void>());
        if (status != nullptr) ort.releaseStatus(status);
      }
    }
    calloc.free(outputNamesPtr);
    if (inputName != null) calloc.free(inputName);
    if (inputTensor != nullptr) ort.releaseValue(inputTensor);
    if (session != nullptr) ort.releaseSession(session);
    if (memoryInfo != nullptr) ort.releaseMemoryInfo(memoryInfo);
    if (options != nullptr) ort.releaseSessionOptions(options);
    if (env != nullptr) ort.releaseEnv(env);
    calloc.free(dataPtr);
    calloc.free(shapeInfoPtr);
    calloc.free(dimCount);
    calloc.free(outCount);
    calloc.free(handle);
    calloc.free(inputValues);
    calloc.free(inputNames);
    calloc.free(shape);
    calloc.free(inputData);
  }
}
