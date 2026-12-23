import 'dart:js_interop';
import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

class ChannelPlaybackFrame extends StatefulWidget {
  const ChannelPlaybackFrame({super.key,required this.html,required this.nonce,required this.onResult,this.config});
  final String html,nonce;
  final Map<String,dynamic>? config;
  final ValueChanged<Map<String,dynamic>> onResult;
  @override
  State<ChannelPlaybackFrame> createState()=>_ChannelPlaybackFrameState();
}
class _ChannelPlaybackFrameState extends State<ChannelPlaybackFrame> {
  web.HTMLIFrameElement? frame;
  String? blobUrl;
  late final JSFunction listener;
  @override
  void initState(){super.initState();listener=((web.MessageEvent event){
    // W3-17: Blob document inherits this origin; require both the exact
    // frame window and our own origin before trusting any message.
    if(frame==null||event.source!=frame!.contentWindow||
        event.origin!=web.window.location.origin)return;
    final data=event.data.dartify();
    if(data is Map){
      final row=Map<String,dynamic>.from(data);
      // W3-17/C4: generic Blob document asks for its config; the
      // ClearKey pair travels by postMessage, never inside the HTML.
      if(row['type']=='nca-probe-ready'&&widget.config!=null){
        frame!.contentWindow?.postMessage(
          {'type':'nca-probe-config','config':widget.config}.jsify(),
          web.window.location.origin.toJS);
        return;
      }
      if(row['nonce']==widget.nonce)widget.onResult(row);
    }
  }).toJS;web.window.addEventListener('message',listener);}
  @override
  void dispose(){
    web.window.removeEventListener('message',listener);
    frame?.src='about:blank';
    if(blobUrl!=null)web.URL.revokeObjectURL(blobUrl!);
    super.dispose();
  }
  @override
  Widget build(BuildContext context)=>HtmlElementView.fromTagName(tagName:'iframe',onElementCreated:(element){
    frame=element as web.HTMLIFrameElement;
    // This is our generated document, never provider HTML. A real origin is
    // required for browser encrypted-media APIs used by configured ClearKey;
    // a Blob URL inherits this origin without srcdoc exposing the document.
    frame!.setAttribute('sandbox','allow-scripts allow-same-origin');frame!.setAttribute('allow','autoplay; encrypted-media; fullscreen');
    frame!.setAttribute('referrerpolicy','no-referrer');frame!.style.width='100%';frame!.style.height='100%';frame!.style.border='0';
    final blob=web.Blob([widget.html.toJS].toJS,
      web.BlobPropertyBag(type:'text/html'));
    blobUrl=web.URL.createObjectURL(blob);
    frame!.src=blobUrl!;
  });
}
