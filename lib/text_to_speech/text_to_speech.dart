import 'package:ailia_voice/ailia_voice.dart' as ailia_voice_dart;
import 'package:ailia_voice/ailia_voice_model.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:wav/wav.dart';

import 'package:flutter/services.dart';

import 'dart:typed_data';

import '../utils/download_model.dart';
import '../utils/qnn_env.dart';

class Speaker {
  void play(AiliaVoiceResult audio, String outputPath) async {
    Float64List channel = Float64List(audio.pcm.length);
    for (int i = 0; i < channel.length; i++) {
      channel[i] = audio.pcm[i];
    }

    List<Float64List> channels = List<Float64List>.empty(growable: true);
    channels.add(channel);

    Wav wav = Wav(channels, audio.sampleRate, WavFormat.pcm16bit);

    await wav.writeFile(outputPath);

    final player = AudioPlayer();
    await player.play(DeviceFileSource(outputPath));
  }
}

/// Text to speech using ailia Voice. The model stays open across runs:
/// loading the model, the dictionaries and the reference audio
/// (SetReference) only happens on the first run, so the second and
/// later syntheses skip straight to G2P + inference.
class TextToSpeech {
  final _speaker = Speaker();
  final _ailiaVoiceModel = AiliaVoiceModel();

  static const int MODEL_TYPE_TACOTRON2 = 0;
  static const int MODEL_TYPE_GPT_SOVITS_JA = 1;
  static const int MODEL_TYPE_GPT_SOVITS_EN = 2;
  static const int MODEL_TYPE_GPT_SOVITS_ZH = 3;
  static const int MODEL_TYPE_GPT_SOVITS_V2_PRO_JA = 4;
  static const int MODEL_TYPE_GPT_SOVITS_V2_PRO_DISTILL_SMALL_JA = 5;
  static const int MODEL_TYPE_GPT_SOVITS_V2_PRO_DISTILL_BASE_JA = 6;

  int? _openedModelType;
  int? _openedEnv;

  static List<String?> voiceFiles(int modelType, String? soc) {
    if (soc == null) return _v2ProFiles(modelType)!;
    if (modelType != MODEL_TYPE_GPT_SOVITS_V2_PRO_JA) {
      throw UnsupportedError('QNN requires GPT-SoVITS V2 Pro Normal');
    }
    final files = _v2ProFiles(modelType)!;
    return [files[0], voiceQnnPath(soc), null, files[3], null, files[5]];
  }

  static void openVoice(AiliaVoiceModel model, String root, int type,
      String? soc, int env) {
    final paths = [for (final file in voiceFiles(type, soc))
      file == null ? null : '$root/$file'];
    model.openGPTSoVITSV2ProModel(paths[0]!, paths[1]!, paths[2], paths[3]!,
        paths[4], paths[5]!, null, null, env);
  }

  bool _referenceReady = false;

  bool _isGPTSoVITS(int modelType) {
    return _isGPTSoVITSV1(modelType) || _v2ProFiles(modelType) != null;
  }

  /// Model files of the V2Pro models, relative to the model directory, in
  /// open order: t2s encoder, first / stage decoders, cnhubert, vits, sv.
  /// The distilled sizes swap the t2s models and the VITS model. Files
  /// live under per-version folders so they do not clash with the V1
  /// files of the same name. Returns null for other model types.
  static List<String>? _v2ProFiles(int modelType) {
    const v2Pro = "gpt-sovits-v2-pro";
    const distill = "gpt-sovits-v2-pro-distill";
    final size = switch (modelType) {
      MODEL_TYPE_GPT_SOVITS_V2_PRO_DISTILL_SMALL_JA => "small",
      MODEL_TYPE_GPT_SOVITS_V2_PRO_DISTILL_BASE_JA => "base",
      _ => null,
    };
    if (size != null) {
      return [
        "$distill/t2s_encoder_distill_$size.onnx",
        "$distill/t2s_fsdec_distill_$size.onnx",
        "$distill/t2s_sdec_distill_$size.opt.onnx",
        "$v2Pro/cnhubert.onnx",
        "$distill/vits_distill_$size.onnx",
        "$v2Pro/sv.onnx",
      ];
    }
    if (modelType != MODEL_TYPE_GPT_SOVITS_V2_PRO_JA) return null;
    // The Chinese BERT is only needed for Chinese text, so it is not used.
    return [
      "$v2Pro/t2s_encoder.onnx",
      "$v2Pro/t2s_fsdec.onnx",
      "$v2Pro/t2s_sdec.opt.onnx",
      "$v2Pro/cnhubert.onnx",
      "$v2Pro/vits.onnx",
      "$v2Pro/sv.onnx",
    ];
  }

  bool _isGPTSoVITSV1(int modelType) {
    return modelType == MODEL_TYPE_GPT_SOVITS_JA ||
        modelType == MODEL_TYPE_GPT_SOVITS_EN ||
        modelType == MODEL_TYPE_GPT_SOVITS_ZH;
  }

  /// Whether [text] is English: it has Latin letters and no Japanese,
  /// Chinese or Korean characters (kana, CJK ideographs, hangul or
  /// full-width forms). The V2Pro models read such text with the English
  /// G2P; mixed text keeps the Japanese one.
  static bool isEnglishText(String text) {
    if (!RegExp(r'[A-Za-z]').hasMatch(text)) return false;
    return !RegExp(r'[\u3000-\u30FF\u3400-\u4DBF\u4E00-\u9FFF'
            r'\uAC00-\uD7AF\uF900-\uFAFF\uFF00-\uFFEF]')
        .hasMatch(text);
  }

  List<String> getModelList(int modelType, {String? soc}) {
    List<String> modelList = List<String>.empty(growable: true);

    if (_isGPTSoVITS(modelType)) {
      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/char.bin");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/COPYING");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/left-id.def");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/matrix.bin");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/pos-id.def");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/rewrite.def");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/right-id.def");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/sys.dic");

      modelList.add("open_jtalk/open_jtalk_dic_utf_8-1.11");
      modelList.add("open_jtalk_dic_utf_8-1.11/unk.dic");
    }

    // V2Pro reads English input text with the English G2P.
    if (modelType == MODEL_TYPE_GPT_SOVITS_EN ||
        modelType == MODEL_TYPE_GPT_SOVITS_ZH ||
        _v2ProFiles(modelType) != null) {
      modelList.add("g2p_en");
      modelList.add("averaged_perceptron_tagger_classes.txt");

      modelList.add("g2p_en");
      modelList.add("averaged_perceptron_tagger_tagdict.txt");

      modelList.add("g2p_en");
      modelList.add("averaged_perceptron_tagger_weights.txt");

      modelList.add("g2p_en");
      modelList.add("cmudict");

      modelList.add("g2p_en");
      modelList.add("g2p_decoder.onnx");

      modelList.add("g2p_en");
      modelList.add("g2p_encoder.onnx");

      modelList.add("g2p_en");
      modelList.add("homographs.en");
    }

    // Chinese G2P dictionary (GPT-SoVITS V1 ZH)
    if (modelType == MODEL_TYPE_GPT_SOVITS_ZH) {
      modelList.add("g2p_cn");
      modelList.add("pinyin.txt");

      modelList.add("g2p_cn");
      modelList.add("opencpop-strict.txt");

      modelList.add("g2p_cn");
      modelList.add("jieba.dict.utf8");

      modelList.add("g2p_cn");
      modelList.add("hmm_model.utf8");

      modelList.add("g2p_cn");
      modelList.add("user.dict.utf8");

      modelList.add("g2p_cn");
      modelList.add("idf.utf8");

      modelList.add("g2p_cn");
      modelList.add("stop_words.utf8");
    }

    if (modelType == MODEL_TYPE_TACOTRON2) {
      modelList.add("tacotron2");
      modelList.add("encoder.onnx");

      modelList.add("tacotron2");
      modelList.add("decoder_iter.onnx");

      modelList.add("tacotron2");
      modelList.add("postnet.onnx");

      modelList.add("tacotron2");
      modelList.add("waveglow.onnx");
    }

    if (_isGPTSoVITSV1(modelType)) {
      modelList.add("gpt-sovits");
      modelList.add("t2s_encoder.onnx");

      modelList.add("gpt-sovits");
      modelList.add("t2s_fsdec.onnx");

      modelList.add("gpt-sovits");
      modelList.add("t2s_sdec.opt.onnx");

      modelList.add("gpt-sovits");
      modelList.add("vits.onnx");

      modelList.add("gpt-sovits");
      modelList.add("cnhubert.onnx");
    }

    final v2ProFiles = _v2ProFiles(modelType);
    if (v2ProFiles != null) {
      for (final file in voiceFiles(modelType, soc).whereType<String>()) {
        // The download folder on the server matches the local folder.
        modelList.add(file.endsWith('.qnn') ? voiceQnnFolder : file.substring(0, file.indexOf('/')));
        modelList.add(file);
      }
    }

    return modelList;
  }

  /// Opens the voice model and its dictionaries. Calling again with the
  /// same model type is a no-op, so consecutive runs reuse the loaded
  /// model and its reference feature.
  Future<void> open(int modelType, {int? env}) async {
    if (_openedModelType == modelType && _openedEnv == env) {
      return;
    }
    close();

    if (modelType == MODEL_TYPE_TACOTRON2) {
      _ailiaVoiceModel.openModel(
          await getModelPath("encoder.onnx"),
          await getModelPath("decoder_iter.onnx"),
          await getModelPath("postnet.onnx"),
          await getModelPath("waveglow.onnx"),
          null,
          ailia_voice_dart.AILIA_VOICE_MODEL_TYPE_TACOTRON2,
          ailia_voice_dart.AILIA_VOICE_CLEANER_TYPE_BASIC,
          ailia_voice_dart.AILIA_ENVIRONMENT_ID_AUTO);
    } else if (_v2ProFiles(modelType) != null) {
      openVoice(_ailiaVoiceModel, await getModelPath(''), modelType,
          env == speechQnnEnvId ? voiceQnnSoc! : null,
          speechEngineEnvId(env ?? ailia_voice_dart.AILIA_ENVIRONMENT_ID_AUTO));
    } else {
      _ailiaVoiceModel.openModel(
          await getModelPath("t2s_encoder.onnx"),
          await getModelPath("t2s_fsdec.onnx"),
          await getModelPath("t2s_sdec.opt.onnx"),
          await getModelPath("vits.onnx"),
          await getModelPath("cnhubert.onnx"),
          ailia_voice_dart.AILIA_VOICE_MODEL_TYPE_GPT_SOVITS,
          ailia_voice_dart.AILIA_VOICE_CLEANER_TYPE_BASIC,
          ailia_voice_dart.AILIA_ENVIRONMENT_ID_AUTO);
    }

    if (_isGPTSoVITS(modelType)) {
      _ailiaVoiceModel.openDictionary(
          await getModelPath("open_jtalk_dic_utf_8-1.11/"),
          ailia_voice_dart.AILIA_VOICE_DICTIONARY_TYPE_OPEN_JTALK);
    }
    // The English and Chinese G2P dictionary files are downloaded flat
    // into the model root. V2Pro needs the English one for English input.
    if (modelType == MODEL_TYPE_GPT_SOVITS_EN ||
        modelType == MODEL_TYPE_GPT_SOVITS_ZH ||
        _v2ProFiles(modelType) != null) {
      _ailiaVoiceModel.openDictionary(await getModelPath("/"),
          ailia_voice_dart.AILIA_VOICE_DICTIONARY_TYPE_G2P_EN);
    }
    if (modelType == MODEL_TYPE_GPT_SOVITS_ZH) {
      _ailiaVoiceModel.openDictionary(await getModelPath("/"),
          ailia_voice_dart.AILIA_VOICE_DICTIONARY_TYPE_G2P_CN);
    }

    _openedModelType = modelType;
    _openedEnv = env;
    _referenceReady = false;
  }

  /// Synthesizes [targetText] into [outputPath] and plays it. Opens
  /// the model on the first run; later runs reuse the opened instance
  /// and skip SetReference for speed.
  Future<void> inference(
      String targetText, String outputPath, int modelType, {int? env}) async {
    final audio = await synthesize(targetText, modelType, env: env);
    _speaker.play(audio, outputPath);
  }

  /// Synthesizes [targetText] without playing it.
  Future<AiliaVoiceResult> synthesize(String targetText, int modelType, {int? env}) async {
    await open(modelType, env: env);

    if (_isGPTSoVITS(modelType) && !_referenceReady) {
      ByteData data = await rootBundle.load("assets/reference_audio_girl.wav");
      final wav = Wav.read(data.buffer.asUint8List());

      List<double> pcm = List<double>.empty(growable: true);

      for (int i = 0; i < wav.channels[0].length; ++i) {
        for (int j = 0; j < wav.channels.length; ++j) {
          pcm.add(wav.channels[j][i]);
        }
      }

      // The reference feature stays Japanese regardless of the target
      // language because the reference audio itself is Japanese speech.
      String referenceFeature = _ailiaVoiceModel.g2p("水をマレーシアから買わなくてはならない。",
          ailia_voice_dart.AILIA_VOICE_G2P_TYPE_GPT_SOVITS_JA);
      _ailiaVoiceModel.setReference(
          pcm, wav.samplesPerSecond, wav.channels.length, referenceFeature);
      // The opened model keeps the reference feature.
      _referenceReady = true;
    }

    String targetFeature = targetText;
    if (_v2ProFiles(modelType) != null && isEnglishText(targetText)) {
      // V2Pro (JA/EN) switches to the English G2P for English input.
      targetFeature = _ailiaVoiceModel.g2p(
          targetText, ailia_voice_dart.AILIA_VOICE_G2P_TYPE_GPT_SOVITS_EN);
    } else if (modelType == MODEL_TYPE_GPT_SOVITS_JA ||
        _v2ProFiles(modelType) != null) {
      targetFeature = _ailiaVoiceModel.g2p(
          targetText, ailia_voice_dart.AILIA_VOICE_G2P_TYPE_GPT_SOVITS_JA);
    } else if (modelType == MODEL_TYPE_GPT_SOVITS_EN) {
      targetFeature = _ailiaVoiceModel.g2p(
          targetText, ailia_voice_dart.AILIA_VOICE_G2P_TYPE_GPT_SOVITS_EN);
    } else if (modelType == MODEL_TYPE_GPT_SOVITS_ZH) {
      targetFeature = _ailiaVoiceModel.g2p(
          targetText, ailia_voice_dart.AILIA_VOICE_G2P_TYPE_GPT_SOVITS_ZH);
    }
    return _ailiaVoiceModel.inference(targetFeature);
  }

  /// Releases the model; the next run reopens it.
  void close() {
    _ailiaVoiceModel.close();
    _openedModelType = null;
    _referenceReady = false;
  }
}
