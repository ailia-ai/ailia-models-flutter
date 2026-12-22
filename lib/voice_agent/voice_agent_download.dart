import 'dart:io';

import '../utils/model_downloader.dart';
import 'voice_agent_config.dart';

class VoiceAgentDownloader extends ModelDownloader {
  VoiceAgentDownloader({super.client});

  @override
  Future<void> download(Uri url, File file, DownloadProgress progress) async {
    try {
      await super.download(url, file, progress);
    } on DownloadCancelled {
      throw const VoiceAgentCancelled();
    }
  }
}
