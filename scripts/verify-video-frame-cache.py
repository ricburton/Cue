#!/usr/bin/env python3
"""Compile the actual frame-cache actor with stub decoding, without app/UI/cloud work."""
from pathlib import Path
import hashlib
import subprocess
import tempfile
ROOT = Path(__file__).resolve().parents[1]
path = ROOT / 'Cue/VideoExperimentFrameCache.swift'
source = path.read_text()
actor = source[source.index('actor VideoExperimentFrameCache {'):source.index('/// Photos callbacks')]
STUBS = r"""import Foundation
import CoreGraphics
final class CGImage: @unchecked Sendable { let bytesPerRow = 2880; let height = 405 }
final class UIImage: NSObject, @unchecked Sendable { let cgImage: CGImage?; init(cgImage: CGImage) { self.cgImage = cgImage } }
struct CMTime: Sendable { var value: Int64 = 0; var timescale: Int32 = 600; static let zero = CMTime() }
final class AVAsset: @unchecked Sendable { let id: String; init(_ id: String) { self.id=id } }
final class PHAsset: @unchecked Sendable { let id: String; init(_ id: String) { self.id=id }; static func fetchAssets(withLocalIdentifiers ids: [String], options: Int?) -> Fetch { Fetch(firstObject: PHAsset(ids[0])) } }
struct Fetch { let firstObject: PHAsset? }
final class AVAssetImageGenerator: @unchecked Sendable { let asset: AVAsset; init(asset: AVAsset) { self.asset=asset }; var appliesPreferredTrackTransform=false; var maximumSize=CGSize.zero; var requestedTimeToleranceBefore=CMTime.zero; var requestedTimeToleranceAfter=CMTime.zero }
final class Trace: @unchecked Sendable {
 static let shared=Trace(); let lock=NSLock(); var started:[String:Int]=[:]; var canceled:[String:Int]=[:]; var pending:[UUID:(String,CheckedContinuation<CGImage?,Never>)]=[:]
 func begin(_ token: UUID,_ id: String,_ continuation: CheckedContinuation<CGImage?,Never>) { lock.lock(); started[id,default:0]+=1; pending[token]=(id,continuation); lock.unlock() }
 func cancel(_ token: UUID) { lock.lock(); let item=pending.removeValue(forKey:token); if let item { canceled[item.0,default:0]+=1 }; lock.unlock(); item?.1.resume(returning:nil) }
 func completeAll() { lock.lock(); let items=Array(pending.values); pending.removeAll(); lock.unlock(); for item in items { item.1.resume(returning:CGImage()) } }
 func complete(_ id: String) { lock.lock(); let tokens=pending.filter{$0.value.0 == id}.map(\.key); let items=tokens.compactMap{pending.removeValue(forKey:$0)}; lock.unlock(); for item in items { item.1.resume(returning:CGImage()) } }
 func starts(_ id: String)->Int { lock.lock(); defer{lock.unlock()}; return started[id,default:0] }
 func cancels(_ id: String)->Int { lock.lock(); defer{lock.unlock()}; return canceled[id,default:0] }
}
nonisolated private final class ExperimentFrameOperation: @unchecked Sendable {
 let token=UUID(); func asset(for photo:PHAsset) async->AVAsset? { AVAsset(photo.id) }
 func frame(using generator:AVAssetImageGenerator,at time:CMTime) async->CGImage? { await withCheckedContinuation { Trace.shared.begin(token,generator.asset.id,$0) } }
 func cancel(){ Trace.shared.cancel(token) }; func finish(){}
}

final class AVPlayerItem: @unchecked Sendable { let asset: AVAsset; init(_ asset: AVAsset) { self.asset = asset } }
@MainActor final class CatalogMediaTransfer {
 static let shared = CatalogMediaTransfer()
 let states = ["same-mix": 1]
 func localURL(for item: CatalogMediaItem) -> URL? { nil }
 func playerItem(for item: CatalogMediaItem) -> AVPlayerItem { AVPlayerItem(AVAsset(item.sha256)) }
}
"""
CHECKS = r"""@main struct Verify {
 static func pause() async { try? await Task.sleep(nanoseconds:50_000_000) }
 static func main() async {
 let cache=VideoExperimentFrameCache.shared
 let a1=Task { await cache.thumbnail(for:VideoImageSource(assetIdentifier:"a"),at:1) }
 let b=Task { await cache.thumbnail(for:VideoImageSource(assetIdentifier:"b"),at:1) }
 let c=Task { await cache.thumbnail(for:VideoImageSource(assetIdentifier:"c"),at:1) }
 await pause()
 precondition(Trace.shared.starts("a")==1 && Trace.shared.starts("b")==1 && Trace.shared.starts("c")==1,"three initial slots")
 let a2=Task { await cache.thumbnail(for:VideoImageSource(assetIdentifier:"a"),at:1) }; let d=Task { await cache.thumbnail(for:VideoImageSource(assetIdentifier:"d"),at:1) }
 await pause(); d.cancel(); a1.cancel(); await pause()
 precondition(Trace.shared.starts("d")==0,"abandoned queued request never decodes")
 precondition(Trace.shared.starts("a")==1 && Trace.shared.cancels("a")==0,"shared work survives one consumer leaving")
 a2.cancel(); await pause()
 precondition(Trace.shared.cancels("a")==1,"final consumer cancels running work")
 let replacement=Task { await cache.thumbnail(for:VideoImageSource(assetIdentifier:"a"),at:1) }; await pause()
 precondition(Trace.shared.starts("a")==2,"same-key replacement starts after cancellation")
 Trace.shared.completeAll(); let results=await [b.value,c.value,replacement.value]
 precondition(results.allSatisfy{$0 != nil},"remaining and replacement requests complete")
 let abandoned=await [a1.value,a2.value,d.value]; precondition(abandoned.allSatisfy{$0==nil},"all abandoned callers resolve nil")
 let cached=await cache.thumbnail(for:VideoImageSource(assetIdentifier:"a"),at:1); precondition(cached != nil && Trace.shared.starts("a")==2,"successful result cached")

 let first = CatalogMediaItem(id:"same-mix",kind:.video,title:"Mix",artist:nil,duration:7200,byteSize:12345,sha256:String(repeating:"a",count:64),url:URL(string:"https://example.com/v1.mp4")!,artworkURL:nil,mimeType:"video/mp4",fileExtension:"mp4",version:"1")
 let second = CatalogMediaItem(id:"same-mix",kind:.video,title:"Mix",artist:nil,duration:7200,byteSize:12345,sha256:String(repeating:"b",count:64),url:URL(string:"https://example.com/v2.mp4")!,artworkURL:nil,mimeType:"video/mp4",fileExtension:"mp4",version:"2")
 let oldSource=VideoImageSource(assetIdentifier:first.libraryID,catalogItem:first)
 let newSource=VideoImageSource(assetIdentifier:second.libraryID,catalogItem:second)
 let oldRequest=Task { await cache.thumbnail(for:oldSource,at:13.25) }
 await pause()
 let newRequest=Task { await cache.thumbnail(for:newSource,at:13.25) }
 await pause()
 precondition(Trace.shared.starts(first.sha256)==1 && Trace.shared.starts(second.sha256)==1,"same-ID versions decode their captured exact content independently")
 Trace.shared.complete(second.sha256)
 let newImage=await newRequest.value
 precondition(newImage != nil,"new version completes while old decode remains pending")
 Trace.shared.complete(first.sha256)
 let oldImage=await oldRequest.value
 precondition(oldImage != nil && oldImage !== newImage,"late old version returns its own frame")
 let oldCached=await cache.thumbnail(for:oldSource,at:13.25)
 let newCached=await cache.thumbnail(for:newSource,at:13.25)
 precondition(oldCached === oldImage && newCached === newImage,"late old result cannot overwrite new content cache")
 precondition(Trace.shared.starts(first.sha256)==1 && Trace.shared.starts(second.sha256)==1,"both exact versions are cached without duplicate decoding")
 print("PASS: 13 production actor checks: scheduling/cancellation/ownership plus same-ID version isolation, exact decode snapshots, and late-result cache separation (stub decoder).")

 }
}
"""
with tempfile.TemporaryDirectory(prefix='cue-frame-cache-') as folder:
    folder = Path(folder)
    swift = folder / 'verify.swift'
    binary = folder / 'verify'
    swift.write_text(STUBS + actor + CHECKS)
    print('SHA256 VideoExperimentFrameCache.swift', hashlib.sha256(source.encode()).hexdigest(), flush=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library',
                    str(ROOT / 'Cue/CatalogMediaItem.swift'), str(ROOT / 'Cue/VideoImageSource.swift'),
                    str(swift), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=20)
