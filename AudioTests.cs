using System;
using System.IO;
using Windows.Storage;
using Windows.Media.Transcoding;
using Windows.Media.MediaProperties;
static class AudioTests {
 static void Need(bool v,string s){if(!v)throw new Exception(s);}
 public static void Run(){string root=AppDomain.CurrentDomain.BaseDirectory;string wav=Path.Combine(root,"audio-test.wav");
  using(var w=new BinaryWriter(File.Create(wav))){int n=16000;w.Write(System.Text.Encoding.ASCII.GetBytes("RIFF"));w.Write(36+n*2);w.Write(System.Text.Encoding.ASCII.GetBytes("WAVEfmt "));w.Write(16);w.Write((short)1);w.Write((short)1);w.Write(16000);w.Write(32000);w.Write((short)2);w.Write((short)16);w.Write(System.Text.Encoding.ASCII.GetBytes("data"));w.Write(n*2);for(int i=0;i<n;i++)w.Write((short)(i<8000?20000*Math.Sin(2*Math.PI*80*i/16000):0));}
  var signal=AudioSignal.FromWav(wav,160);Need(signal.Frames.Length==1000&&Math.Abs(signal.Duration-1)<.0001,"WAV duration");float peak=0;for(int i=0;i<500;i++)peak=Math.Max(peak,Math.Abs(signal.Frames[i]));Need(peak>.9&&Math.Abs(signal.Frames[999])<.00001,"filter/silence");Need(PulseDriver.AudioValue(-.5f,60000)==0&&PulseDriver.AudioValue(.5f,60000)==30000,"half-wave motor mapping");
  string mp3=Path.Combine(root,"audio-test.mp3");if(File.Exists(mp3))File.Delete(mp3);
  var so=StorageFile.GetFileFromPathAsync(wav);while(so.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var source=so.GetResults();var fo=StorageFolder.GetFolderFromPathAsync(root);while(fo.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var folder=fo.GetResults();var d=folder.CreateFileAsync("audio-test.mp3");while(d.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var dest=d.GetResults();var t=new MediaTranscoder();var po=t.PrepareFileTranscodeAsync(source,dest,MediaEncodingProfile.CreateMp3(AudioEncodingQuality.Medium));while(po.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);var prepared=po.GetResults();Need(prepared.CanTranscode,"MP3 test fixture encoding: "+prepared.FailureReason);var op=prepared.TranscodeAsync();while(op.Status==Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);op.GetResults();var decoded=AudioSignal.LoadCore(mp3,160);Need(decoded.Frames.Length>800&&decoded.Frames.Length<1400,"MP3 decode duration");peak=0;foreach(float v in decoded.Frames)peak=Math.Max(peak,Math.Abs(v));Need(peak>.8,"MP3 decode amplitude");File.WriteAllText(Path.Combine(root,"audio-test-result.txt"),"PASS: PCM WAV decoding; low-pass filter; silent tail; half-wave motor mapping; Windows MP3 encode/decode round trip. No speaker playback or motor output during tests.");
 }
}
