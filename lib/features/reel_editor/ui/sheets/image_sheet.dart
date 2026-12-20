import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../core/errors/reel_exceptions.dart';
import '../../core/logging/reel_logger.dart';
import '../../providers/image_provider.dart';
import '../../providers/overlay_provider.dart';
import '../../models/reel_project.dart';
import '../../providers/timeline_provider.dart';

/// Image picker for reel — local gallery | camera | Pixabay download — zero overflow md:94
class ReelImageSheet extends ConsumerStatefulWidget {
  /// When set, picking an image replaces this existing overlay instead of
  /// adding a new one — used by the Properties panel "Replace" action.
  final String? replaceId;
  const ReelImageSheet({super.key, this.replaceId});
  @override ConsumerState<ReelImageSheet> createState()=> _S();
}
class _S extends ConsumerState<ReelImageSheet> with SingleTickerProviderStateMixin {
  late TabController _tab;
  final _search = TextEditingController();
  final _picker = ImagePicker();
  @override void initState(){ super.initState(); _tab=TabController(length:3, vsync:this); WidgetsBinding.instance.addPostFrameCallback((_) { ref.read(reelImageProvider.notifier).search(''); ref.read(reelImageProvider.notifier).loadDownloaded();});}
  @override void dispose(){ _tab.dispose(); _search.dispose(); super.dispose();}
  Future<bool> _ensurePermission(ImageSource src) async {
    try {
      Permission perm = src == ImageSource.camera ? Permission.camera : Permission.photos;
      var status = await perm.status;
      if (status.isGranted || status.isLimited) return true;
      status = await perm.request();
      if (status.isGranted || status.isLimited) return true;
      // Android <13 fallback: photos may map to storage
      if (src == ImageSource.gallery && status.isDenied) {
        var storage = await Permission.storage.status;
        if (storage.isGranted) return true;
        storage = await Permission.storage.request();
        if (storage.isGranted) return true;
      }
      if (status.isPermanentlyDenied || status.isDenied) {
        if (!mounted) return false;
        final open = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(src == ImageSource.camera ? 'Camera permission' : 'Photos permission'),
            content: Text(src == ImageSource.camera
                ? 'Camera access is needed to capture photos. Enable it in app settings?'
                : 'Photo library access is needed to pick images. Enable it in app settings?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open settings')),
            ],
          ),
        );
        if (open == true) await openAppSettings();
        throw PermissionException(src == ImageSource.camera ? 'camera_denied' : 'photos_denied',
            src == ImageSource.camera ? 'Camera permission denied' : 'Photo permission denied');
      }
      return false;
    } catch (e) {
      if (e is PermissionException) rethrow;
      ReelLogger.error('perm', 'check', e, code: 'perm');
      return false;
    }
  }

  Future<void> _pick(ImageSource src) async {
    try{
      final ok = await _ensurePermission(src);
      if (!ok) return;
      final x = await _picker.pickImage(source: src, imageQuality: 92);
      if(x==null) return;
      final path = await ref.read(reelImageProvider.notifier).validateLocal(x.path);
      if (path == null) return;
      _addOverlay(path);
    } on PermissionException catch (e) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.message)));
    } catch(e){
      ReelLogger.error('pick', 'image', e, code: 'pick');
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));
    }
  }
  void _addOverlay(String path){
    final notifier = ref.read(overlayProvider.notifier);
    final replaceId = widget.replaceId;
    if (replaceId != null) {
      notifier.replaceOverlay(replaceId, path);
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Image replaced')),
        );
      }
      return;
    }
    final now = ref.read(reelTimelineProvider).currentPosition;
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    notifier.addOverlay(ReelOverlayTrack(id: id, imagePath: path, startTime: now, endTime: now+const Duration(seconds:3)));
    if(mounted) {
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Image added to timeline')));
    }
  }
  @override Widget build(BuildContext context){
    final state = ref.watch(reelImageProvider);
    return DraggableScrollableSheet(initialChildSize: 0.56, maxChildSize: 0.82, minChildSize: 0.35, expand: false, builder:(ctx, ctrl)=> SafeArea(child: Column(children:[
      Center(child: Container(margin: const EdgeInsets.only(top:6, bottom:2), width:32, height:3.5, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)))),
      TabBar(
        controller:_tab,
        labelStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
        unselectedLabelStyle: const TextStyle(fontSize: 11.5),
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
        tabs: const[
          Tab(height: 36, child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.photo_library, size: 15), SizedBox(width: 4), Text('Device')])),
          Tab(height: 36, child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.camera_alt, size: 15), SizedBox(width: 4), Text('Camera')])),
          Tab(height: 36, child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.cloud_download, size: 15), SizedBox(width: 4), Text('Stock')])),
        ],
      ),
      Expanded(child: TabBarView(controller:_tab, children:[
        // Local — downloaded grid
        SingleChildScrollView(controller: ctrl, padding: const EdgeInsets.symmetric(horizontal: 8), child: Column(children:[
          const SizedBox(height:6),
          Wrap(spacing:6, runSpacing:6, children:[
            _actionChip(Icons.photo, 'Gallery', ()=>_pick(ImageSource.gallery)),
            _actionChip(Icons.camera, 'Capture', ()=>_pick(ImageSource.camera)),
          ]),
          const Divider(height: 12),
          if(state.localDownloaded.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text('No downloaded images', style: Theme.of(context).textTheme.bodySmall)),
          LayoutBuilder(builder:(c, bc){
            final w = (bc.maxWidth-18)/4;
            return Wrap(spacing:6, runSpacing:6, children:[for(final img in state.localDownloaded) () {
              final local = img.localPath;
              final valid = local != null && local.isNotEmpty;
              return GestureDetector(
                onTap: valid ? () => _addOverlay(local) : null,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: valid
                      ? Image.file(File(local), width:w, height:w, fit:BoxFit.cover, errorBuilder:(a,b,c)=>Container(width:w,height:w,color:Colors.white10, child: const Icon(Icons.broken_image, size: 16)))
                      : Container(width:w, height:w, color: Colors.white10, child: const Icon(Icons.broken_image, size: 16)),
                ),
              );
            }() ]);})
        ])),
        // Camera quick
        Center(child: Column(mainAxisSize:MainAxisSize.min, children:[
          const Icon(Icons.camera_alt, size:36, color: Colors.white30),
          const SizedBox(height:8),
          FilledButton.icon(onPressed: ()=>_pick(ImageSource.camera), icon: const Icon(Icons.camera, size: 16), label: const Text('Open Camera'), style: FilledButton.styleFrom(visualDensity: VisualDensity.compact)),
          const SizedBox(height:6),
          OutlinedButton.icon(onPressed: ()=>_pick(ImageSource.gallery), icon: const Icon(Icons.collections, size: 16), label: const Text('Pick from Gallery'), style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact)),
        ])),
        // Pixabay
        Column(children:[
          Padding(padding: const EdgeInsets.fromLTRB(8, 6, 8, 4), child: Row(children:[
            Expanded(child: TextField(controller:_search, style: const TextStyle(fontSize: 12.5), decoration: const InputDecoration(hintText:'Search Pixabay...', isDense:true, contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8), border: OutlineInputBorder()), onSubmitted:(v)=>ref.read(reelImageProvider.notifier).search(v))),
            const SizedBox(width:6),
            IconButton.filled(onPressed: ()=>ref.read(reelImageProvider.notifier).search(_search.text), icon: const Icon(Icons.search, size: 18), visualDensity: VisualDensity.compact),
          ])),
          if(state.loading) const LinearProgressIndicator(minHeight: 2),
          if(state.error!=null) Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), child: Text(state.error!, style: const TextStyle(color:Colors.redAccent, fontSize:11))),
          Expanded(child: GridView.builder(controller: ctrl, padding: const EdgeInsets.all(6), gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount:4, crossAxisSpacing:6, mainAxisSpacing:6), itemCount: state.pixabay.length, itemBuilder:(c,i){
            final img = state.pixabay[i];
            final downloadedMatch = state.localDownloaded
                .where((d) =>
                    d.id == img.id &&
                    d.localPath != null &&
                    d.localPath!.isNotEmpty)
                .firstOrNull;
            final isDownloaded = img.isDownloaded || downloadedMatch != null;
            final localPath = (img.localPath != null && img.localPath!.isNotEmpty)
                ? img.localPath
                : downloadedMatch?.localPath;
            return GestureDetector(onTap: () async {
              if (localPath != null && File(localPath).existsSync()) {
                _addOverlay(localPath);
                return;
              }
              final path = await ref.read(reelImageProvider.notifier).downloadAndValidate(img);
              if(path!=null) {
                await ref.read(reelImageProvider.notifier).loadDownloaded();
                _addOverlay(path);
              }
            }, child: Stack(fit:StackFit.expand, children:[
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: (localPath != null && File(localPath).existsSync())
                    ? Image.file(File(localPath), fit: BoxFit.cover, errorBuilder:(a,b,c)=>Container(color:Colors.white10))
                    : Image.network(img.thumbnailUrl, fit:BoxFit.cover, errorBuilder:(a,b,c)=>Container(color:Colors.white10)),
              ),
              Positioned(right:4,bottom:4, child: Container(padding: const EdgeInsets.symmetric(horizontal:6,vertical:2), decoration: BoxDecoration(color: isDownloaded ? Colors.green.withValues(alpha: 0.85) : Colors.black54, borderRadius: BorderRadius.circular(10)), child: Icon(isDownloaded ? Icons.check : Icons.download, size:12, color:Colors.white))),
            ]));
          })),
        ]),
      ])),
    ])));}
  Widget _actionChip(IconData ic, String label, VoidCallback cb)=> ActionChip(avatar: Icon(ic,size:16), label: Text(label, style: const TextStyle(fontSize:12)), onPressed: cb);
}
