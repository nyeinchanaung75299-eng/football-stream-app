import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class ChannelPlaybackFrame extends StatelessWidget {
  const ChannelPlaybackFrame({super.key,required this.html,required this.nonce,required this.onResult,this.config});
  final String html,nonce;
  final Map<String,dynamic>? config; // web-only postMessage config (W3-17)
  final ValueChanged<Map<String,dynamic>> onResult;
  @override
  Widget build(BuildContext context)=>InAppWebView(
    initialData:InAppWebViewInitialData(data:html,baseUrl:WebUri('https://nyeinchanaung75299-eng.github.io/football-stream-app/admin/')),
    initialSettings:InAppWebViewSettings(
      javaScriptEnabled:true,
      mediaPlaybackRequiresUserGesture:true,
      allowsInlineMediaPlayback:true,
      allowFileAccess:false,
      allowContentAccess:false,
      javaScriptCanOpenWindowsAutomatically:false,
      supportMultipleWindows:false,
      useShouldOverrideUrlLoading:true,
    ),
    shouldOverrideUrlLoading:(controller,action) async {
      final url=action.request.url?.toString() ?? '';
      // Only the generated document and its stream routes may load.
      return url.startsWith('https://')||url=='about:blank'
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL;
    },
    onCreateWindow:(controller,action) async => false,
    onWebViewCreated:(controller)=>controller.addJavaScriptHandler(handlerName:'ncaProbe',callback:(args){
      if(args.isNotEmpty&&args.first is Map){final row=Map<String,dynamic>.from(args.first as Map);if(row['nonce']==nonce)onResult(row);}
    }),
  );
}
