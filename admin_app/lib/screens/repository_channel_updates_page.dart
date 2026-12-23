import 'package:flutter/material.dart';
import '../services/error_logging.dart';
import '../services/myanmar_time.dart';
import '../services/connected_channel_source.dart';
import 'channels_page.dart';
import '../widgets/admin_feedback.dart';

class RepositoryChannelUpdatesPage extends StatefulWidget {
  const RepositoryChannelUpdatesPage({super.key});
  @override
  State<RepositoryChannelUpdatesPage> createState()=>_RepositoryChannelUpdatesPageState();
}
class _RepositoryChannelUpdatesPageState extends State<RepositoryChannelUpdatesPage>{
  final source=ConnectedChannelSource(source:'repository-imports');
  late Future<Map<String,dynamic>> data=load();
  int page=0;int pageSize=100;bool working=false;
  static const _backendPageSize=100;
  Future<Map<String,dynamic>> load()=>source.request('updates',{'page':AdminSubPaging.backendPage(page,pageSize,_backendPageSize)});
  void refresh(){if(mounted)setState(()=>data=load());}
  String time(Object? value){final t=DateTime.tryParse(value?.toString()??'');return t==null?'Not checked':myanmarLabel(t);}
  Future<void> sync()async{
    if(working)return;
    final ok=await showDialog<bool>(context:context,builder:(dialog)=>AlertDialog(
      title:const Text('Check source updates?'),
      content:const Text('This checks imported channel sources on the server.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(dialog,false),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(dialog,true),child:const Text('Check'))]));
    if(ok!=true||!mounted)return;
    setState(()=>working=true);
    try{
      final result=await source.request('sync');refresh();
      if(mounted)(ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(SnackBar(content:Text(
        '${result['updated_lines']??0} updated • ${result['repaired']??0} published-key repairs • ${result['missing_or_ambiguous']??0} missing/ambiguous')));
    }catch(error,stack){logCaughtError('repository channel updates',error,stack);if(mounted)(ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(const SnackBar(content:Text('Source check unavailable. Saved lines were kept.')));}
    finally{if(mounted)setState(()=>working=false);}
  }
  @override
  Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('Channel source updates'),actions:[
    IconButton(tooltip:'Check source updates',onPressed:working?null:sync,icon:const Icon(Icons.sync)),
  ]),body:AdminMaxWidth(child: FutureBuilder<Map<String,dynamic>>(future:data,builder:(context,snapshot){
    if(snapshot.hasError&&!snapshot.hasData)return AdminErrorPanel(message:'Could not load channel source updates. Check your connection and retry.',onRetry:refresh,retryLabel:'Retry source updates');
    if(!snapshot.hasData)return const Center(child:CircularProgressIndicator());
    final allRows=(snapshot.data!['entries'] as List? ?? const []).whereType<Map>().toList();
    final rows=AdminSubPaging.slice(allRows,page,pageSize,_backendPageSize);
    return Column(children:[
      Padding(padding:const EdgeInsets.all(12),child:Text(snapshot.hasError
        ? 'Refresh failed — showing saved updates. Imported channels are checked hourly.'
        : '${(snapshot.data!['total'] as num?)?.toInt() ?? allRows.length} imported channels • checked hourly. Only configurations verified against published media are updated.')),
      if(working||snapshot.connectionState==ConnectionState.waiting||snapshot.hasError)const LinearProgressIndicator(),
      Expanded(child:RefreshIndicator(onRefresh:()async{refresh();await data;},child:rows.isEmpty?ListView(physics:const AlwaysScrollableScrollPhysics(),children:const [Padding(padding:EdgeInsets.all(24),child:Text('No channel source updates yet. Pull to refresh.'))]):ListView.builder(itemCount:rows.length,itemBuilder:(_,i){
        final row=rows[i];final pending=row['configuration_pending']==true||row['configuration_status']=='requires_drm';
        final missing=row['source_missing']==true;
        return ListTile(title:Text(row['name']?.toString()??row['label']?.toString()??'Channel'),
          leading:Icon(missing?Icons.link_off:pending?Icons.pending_outlined:Icons.sync,color:missing||pending?Colors.orange:null),
          subtitle:Text('${row['repository']}\n${missing?'Source missing / ambiguous':pending?'Configuration pending':row['last_updated_at']!=null?'Updated ${time(row['last_updated_at'])}':'Checked ${time(row['last_source_check'])}'}'
            '${(row['changed_fields'] as List? ?? []).isEmpty?'':' • ${(row['changed_fields'] as List).join(', ')}'}'),
          isThreeLine:true,trailing:IconButton(tooltip:'Manage channel',icon:const Icon(Icons.edit_outlined),onPressed:()async{
            await Navigator.of(context).push(MaterialPageRoute<void>(builder:(_)=>ChannelsPage(initialQuery:row['name']?.toString()??'')));refresh();
          }));
      }))),
      AdminPagination(page:page,pageSize:pageSize,total:(snapshot.data!['total'] as num?)?.toInt()??0,shown:rows.length,
        onPage:(value){final backendChanged=AdminSubPaging.backendPage(value,pageSize,_backendPageSize)!=AdminSubPaging.backendPage(page,pageSize,_backendPageSize);page=value;if(backendChanged){refresh();}else{setState((){});}},
        onPageSize:(value){page=0;pageSize=value;refresh();}),
    ]);
  })));
}
