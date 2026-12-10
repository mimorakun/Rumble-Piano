using System;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using Windows.Storage;
using Windows.Media.Transcoding;
using Windows.Media.MediaProperties;

class AudioSignal {
 public float[] Frames;public double Duration;public const int Rate=1000;
 public static Task<AudioSignal> Load(string path,int cutoff){return Task.Run(()=>LoadCore(path,cutoff));}
 public static AudioSignal LoadCore(string path,int cutoff){
  if(new FileInfo(path).Length>128*1024*1024)throw new Exception("音声ファイルは128MB以内にしてください。");
  if(Path.GetExtension(path).Equals(".wav",StringComparison.OrdinalIgnoreCase)){try{return FromWav(path,cutoff);}catch(NotSupportedException){}}
  string folder=Path.Combine(Path.GetTempPath(),"RumblePiano-"+Guid.NewGuid().ToString("N"));Directory.CreateDirectory(folder);
  try{
   var sourceOp=StorageFile.GetFileFromPathAsync(Path.GetFullPath(path));while(sourceOp.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var source=sourceOp.GetResults();
   var propOp=source.Properties.GetMusicPropertiesAsync();while(propOp.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var properties=propOp.GetResults();if(properties.Duration.TotalSeconds>600)throw new Exception("音声は10分以内にしてください。");
   var folderOp=StorageFolder.GetFolderFromPathAsync(folder);while(folderOp.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var destFolder=folderOp.GetResults();var destOp=destFolder.CreateFileAsync("decoded.wav");while(destOp.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var dest=destOp.GetResults();
   var profile=MediaEncodingProfile.CreateWav(AudioEncodingQuality.Low);profile.Audio=AudioEncodingProperties.CreatePcm(16000,1,16);
   var transcoder=new MediaTranscoder();var prepOp=transcoder.PrepareFileTranscodeAsync(source,dest,profile);while(prepOp.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var prepare=prepOp.GetResults();
   if(!prepare.CanTranscode)throw new Exception("この音声を読み込めません: "+prepare.FailureReason);
   var convertOp=prepare.TranscodeAsync();while(convertOp.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);convertOp.GetResults();return FromWav(dest.Path,cutoff);
  }finally{try{Directory.Delete(folder,true);}catch{}}
 }
 static void Require(bool ok,string message){if(!ok)throw new Exception(message);}
 public static AudioSignal FromWav(string path,int cutoff){
  using(var r=new BinaryReader(File.OpenRead(path))){
   Require(r.BaseStream.Length<=128*1024*1024,"WAVは128MB以内にしてください。");Require(new string(r.ReadChars(4))=="RIFF","WAVヘッダーが不正です。");r.ReadUInt32();Require(new string(r.ReadChars(4))=="WAVE","WAVファイルではありません。");int format=0,channels=0,rate=0,bits=0,align=0;long data=0;int size=0;
   while(r.BaseStream.Position+8<=r.BaseStream.Length){string id=new string(r.ReadChars(4));uint length=r.ReadUInt32();long end=r.BaseStream.Position+length;Require(end<=r.BaseStream.Length,"WAVデータが途中で切れています。");
    if(id=="fmt "){Require(length>=16,"WAV形式が不正です。");format=r.ReadUInt16();channels=r.ReadUInt16();rate=r.ReadInt32();r.ReadUInt32();align=r.ReadUInt16();bits=r.ReadUInt16();if(format==65534&&length>=40){r.ReadUInt16();r.ReadUInt16();r.ReadUInt32();format=r.ReadUInt16();}}
    if(id=="data"){data=r.BaseStream.Position;size=checked((int)length);}r.BaseStream.Position=end+(length&1);
   }
   if(format!=1&&format!=3)throw new NotSupportedException("このWAVはWindowsのデコーダーで変換します。");
   Require(channels>=1&&channels<=8&&rate>=1000&&rate<=384000&&align==channels*(bits/8),"WAVのチャンネル・サンプル形式が不正です。");Require((format==1&&(bits==8||bits==16||bits==24||bits==32))||(format==3&&bits==32),"対応しないWAVサンプル形式です。");Require(data>0&&size>0&&size%align==0,"WAVに音声がありません。");
   int count=size/align;double duration=count/(double)rate;Require(duration<=600,"音声は10分以内にしてください。");var result=new AudioSignal{Duration=duration,Frames=new float[(int)Math.Ceiling(duration*Rate)]};r.BaseStream.Position=data;
   // Two cascaded one-pole filters suppress high audio frequencies before 1 kHz control sampling.
   double alpha=1-Math.Exp(-2*Math.PI*cutoff/rate),s1=0,s2=0,sum=0;int samples=0,target=0;
   for(int i=0;i<count;i++){double mono=0;for(int c=0;c<channels;c++){double v;if(format==3)v=r.ReadSingle();else if(bits==8)v=(r.ReadByte()-128)/128.0;else if(bits==16)v=r.ReadInt16()/32768.0;else if(bits==32)v=r.ReadInt32()/2147483648.0;else{int x=r.ReadByte()|(r.ReadByte()<<8)|(r.ReadByte()<<16);if((x&0x800000)!=0)x|=unchecked((int)0xff000000);v=x/8388608.0;}if(double.IsNaN(v)||double.IsInfinity(v))v=0;mono+=Math.Max(-1,Math.Min(1,v))/channels;}
    s1+=alpha*(mono-s1);s2+=alpha*(s1-s2);sum+=s2;samples++;
    int frame=(int)((long)(i+1)*Rate/rate);if(frame>target){if(target<result.Frames.Length)result.Frames[target]=(float)(sum/samples);target++;sum=0;samples=0;}
   }
   if(samples>0&&target<result.Frames.Length)result.Frames[target]=(float)(sum/samples);float peak=0;foreach(float v in result.Frames)peak=Math.Max(peak,Math.Abs(v));if(peak>0.01f)for(int i=0;i<result.Frames.Length;i++)result.Frames[i]=result.Frames[i]*0.95f/peak;return result;
  }
 }
}
