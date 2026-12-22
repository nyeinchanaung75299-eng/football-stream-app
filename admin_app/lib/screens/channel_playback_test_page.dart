import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../network_endpoints.dart';
import '../services/error_logging.dart';
import '../services/function_gateway.dart';
import '../services/channel_playback_document.dart';
import '../widgets/channel_playback_frame.dart';
import '../widgets/admin_feedback.dart';

class ChannelPlaybackTestPage extends StatefulWidget {
  const ChannelPlaybackTestPage({super.key,required this.lineId,required this.channelId});
  final String lineId,channelId;
  @override
  State<ChannelPlaybackTestPage> createState()=>_ChannelPlaybackTestPageState();
}
class _ChannelPlaybackTestPageState extends State<ChannelPlaybackTestPage> {
  final nonce=List.generate(20,(_)=>Random.secure().nextInt(256)).join('-');
  late Future<Map<String,dynamic>> preview=load();
  String? status;
  bool recorded=false;
  Future<Map<String,dynamic>> load()async{
    final raw=await FunctionGateway.invoke('stream-health',body:{'action':'preview','channel_line_id':widget.lineId});
    final result=Map<String,dynamic>.from(raw as Map);
    // Cloudflare only: test playback must not ride Vercel (A-44/A-45).
    // A7: probe bases in parallel (was sequential 8s each); first hit wins.
    final bases=publicApiBases().where((b)=>b!=vercelBackupBase).toList();
    Future<Map<String,dynamic>?> probe(String base)async{
      try{
        final response=await http.get(Uri.parse('$base/channels/${widget.channelId}/streams')).timeout(const Duration(seconds:8));
        if(response.statusCode!=200)return null;
        final data=jsonDecode(response.body) as Map;
        for(final row in (data['streams'] as List? ?? const [])){
          if(row is Map&&row['id']==widget.lineId)return Map<String,dynamic>.from(row);
        }
      }catch(error,stack){logCaughtError('channel playback probe',error,stack);}
      return null;
    }
    // A2-26: first hit wins; don't wait for the slowest base.
    final winner=Completer<Map<String,dynamic>?>();
    var pending=bases.length;
    if(pending==0)winner.complete(null);
    for(final base in bases){
      unawaited(probe(base).then((hit){
        if(hit!=null&&!winner.isCompleted)winner.complete(hit);
        else if(--pending==0&&!winner.isCompleted)winner.complete(null);
      }));
    }
    final hit=await winner.future;
    if(hit!=null){result['line']=hit;return result;}
    throw StateError('No configured playback route. Check this line’s DRM configuration and visibility.');
  }
  Map<String,dynamic>? _pendingResult;
  bool _recording=false;
  Future<void> onResult(Map<String,dynamic> data)async{
    if(recorded||_recording)return; // A2-26: no duplicate records
    _recording=true;
    _pendingResult=data;
    try{
      final loaded=await preview;
      await FunctionGateway.invoke('stream-health',body:{'action':'record_playback','channel_line_id':widget.lineId,
        'version':loaded['version'],...data,'device':kIsWeb?'Admin Web':defaultTargetPlatform.name})
          .timeout(const Duration(seconds:12));
      recorded=true; // only after the save succeeds: retry stays possible
      if(mounted)setState(()=>status=data['status']=='verified'?'Decoded video verified on this device':data['status']=='unsupported'?'Unsupported on this device':'Video test failed on this device');
    }catch(error,stack){logCaughtError('channel playback result save',error,stack);if(mounted)setState(()=>status='The result could not be saved. Tap Retry save.');}
    finally{_recording=false;}
  }
  @override
  Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('Test Video')),body:AdminMaxWidth(child: FutureBuilder<Map<String,dynamic>>(
    future:preview,builder:(context,snapshot){
      if(snapshot.hasError&&!snapshot.hasData)return AdminErrorPanel(
        message:'No configured playback route. Check DRM configuration and channel visibility, then retry.',
        onRetry:()=>setState((){recorded=false;status=null;preview=load();}),
        retryLabel:'Retry video test');
      if(!snapshot.hasData)return const Center(child:CircularProgressIndicator());
      return Column(children:[if(status!=null)Padding(padding:const EdgeInsets.all(12),child:Row(children:[Expanded(child:Text(status!)),if(!recorded&&_pendingResult!=null)TextButton(onPressed:()=>onResult(_pendingResult!),child:const Text('Retry save'))])),
        Expanded(child:ChannelPlaybackFrame(
          html:channelPlaybackDocument(Map<String,dynamic>.from(snapshot.data!['line'] as Map),nonce,embedConfig:!kIsWeb),
          nonce:nonce,onResult:onResult,
          config:kIsWeb?channelPlaybackConfig(Map<String,dynamic>.from(snapshot.data!['line'] as Map),nonce):null))]);
    })));
}
