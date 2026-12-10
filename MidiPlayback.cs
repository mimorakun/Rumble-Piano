using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

class MidiMessage {public double Time;public uint Data;}

interface IMidiOutput:IDisposable {void Send(uint data);void Reset();}
sealed class WindowsMidiOutput:IMidiOutput {
 IntPtr handle;
 [DllImport("winmm.dll")]static extern uint midiOutOpen(out IntPtr h,uint id,UIntPtr callback,UIntPtr instance,uint flags);
 [DllImport("winmm.dll")]static extern uint midiOutShortMsg(IntPtr h,uint message);
 [DllImport("winmm.dll")]static extern uint midiOutReset(IntPtr h);
 [DllImport("winmm.dll")]static extern uint midiOutClose(IntPtr h);
 public WindowsMidiOutput(){Check(midiOutOpen(out handle,uint.MaxValue,UIntPtr.Zero,UIntPtr.Zero,0));try{
  for(int ch=0;ch<16;ch++){Send((uint)(176|ch|(121<<8)));Send((uint)(176|ch));Send((uint)(176|ch|(32<<8)));Send((uint)(192|ch));Send((uint)(176|ch|(7<<8)|(100<<16)));Send((uint)(176|ch|(10<<8)|(64<<16)));Send((uint)(224|ch|(64<<16)));}
 }catch{Dispose();throw;}}
 static void Check(uint error){if(error!=0)throw new Exception("WindowsのMIDI音源を使用できません（エラー "+error+"）。「MIDIの音を鳴らす」をOFFにすると振動のみで再生できます。");}
 public void Send(uint data){Check(midiOutShortMsg(handle,data));}
 public void Reset(){if(handle!=IntPtr.Zero)Check(midiOutReset(handle));}
 public void Dispose(){if(handle==IntPtr.Zero)return;IntPtr h=handle;handle=IntPtr.Zero;midiOutReset(h);midiOutClose(h);}
}

// All event times use the parsed tempo map and one elapsed-time clock.
sealed class MidiSyncCursor {
 readonly MidiSong song;readonly List<MidiSlice> slices;readonly IMidiOutput output;
 readonly Action<MidiSlice,double> vibrate;readonly double speed,offset,lead;
 int messageIndex,sliceIndex=-1;bool vibrationEnded;readonly IMidiVibration routed;
 public double AudioTime,VibrationTime;public bool Complete {get;private set;}
 public int Pitch {get{if(routed!=null)return routed.Pitch;return sliceIndex>=0&&sliceIndex<slices.Count&&!vibrationEnded?slices[sliceIndex].Pitch:-1;}}
 public MidiSyncCursor(MidiSong song,List<MidiSlice> slices,IMidiOutput output,Action<MidiSlice,double> vibrate,double speed,double offset,IMidiVibration routed=null){
  this.routed=routed;this.song=song;this.slices=slices;this.output=output;this.vibrate=vibrate;this.speed=speed;this.offset=offset;lead=Math.Max(0,-offset);
 }
 public void Step(double elapsed){
  AudioTime=(elapsed-lead)*speed;VibrationTime=(elapsed-lead-offset)*speed;
  while(messageIndex<song.Messages.Count&&song.Messages[messageIndex].Time<=AudioTime){if(output!=null)output.Send(song.Messages[messageIndex].Data);messageIndex++;}
  if(VibrationTime>=song.Duration){if(!vibrationEnded){if(routed!=null)routed.Silence();else vibrate(null,0);vibrationEnded=true;}}
  else if(VibrationTime>=0&&routed!=null)routed.Step(VibrationTime);
  else if(VibrationTime>=0){int next=sliceIndex;while(next+1<slices.Count&&slices[next+1].Start<=VibrationTime)next++;
   if(next!=sliceIndex){sliceIndex=next;if(next>=0){var s=slices[next];vibrate(s,Math.Max(.001,(s.End-VibrationTime)/speed));}}}
  Complete=AudioTime>=song.Duration&&VibrationTime>=song.Duration;
 }
 public double NextElapsed {get{
  if(routed==null)return double.NaN;
  double audio=messageIndex<song.Messages.Count?song.Messages[messageIndex].Time:song.Duration;
  double nextAudio=AudioTime<song.Duration?lead+audio/speed:double.PositiveInfinity;
  double nextVibration=VibrationTime<0?lead+offset:(vibrationEnded?double.PositiveInfinity:lead+offset+Math.Min(song.Duration,routed.NextTime)/speed);
  return Math.Min(nextAudio,nextVibration);
 }}
 public void Silence(){try{if(output!=null)output.Reset();}finally{if(routed!=null)routed.Silence();else vibrate(null,0);}}
 public void Restore(){
  // Restore controller/program state in source order without replaying past notes.
  if(output!=null){for(int i=0;i<messageIndex;i++){uint data=song.Messages[i].Data;int kind=(int)data&240;if(kind!=128&&kind!=144)output.Send(data);}
   foreach(var n in song.Tones)if(n.Start<=AudioTime&&n.End>AudioTime)output.Send((uint)(144|n.Channel|(n.Pitch<<8)|(n.Velocity<<16)));}
  sliceIndex=-1;vibrationEnded=false;if(routed!=null)routed.Restore();
 }
}

sealed class MidiPlayback:IDisposable {
 [DllImport("winmm.dll")]static extern uint timeBeginPeriod(uint period);
 [DllImport("winmm.dll")]static extern uint timeEndPeriod(uint period);
 readonly object gate=new object();readonly AutoResetEvent wake=new AutoResetEvent(false);readonly Stopwatch clock=new Stopwatch();
 readonly MidiSyncCursor cursor;readonly IMidiOutput output;Thread worker;bool stopped,paused,disposed,complete;string error="";
 public MidiPlayback(MidiSong song,List<MidiSlice> slices,bool sound,Action<MidiSlice,double> vibrate,double speed,double offset):this(song,slices,sound?new WindowsMidiOutput():null,vibrate,speed,offset){}
 internal MidiPlayback(MidiSong song,List<MidiSlice> slices,IMidiOutput output,Action<MidiSlice,double> vibrate,double speed,double offset){
  this.output=output;cursor=new MidiSyncCursor(song,slices,output,vibrate,speed,offset);
 }
 public MidiPlayback(MidiSong song,List<MidiSlice> slices,bool sound,IMidiVibration routed,double speed,double offset){
  output=sound?new WindowsMidiOutput():null;cursor=new MidiSyncCursor(song,slices,output,null,speed,offset,routed);
 }
 public bool Paused {get{lock(gate)return paused;}}
 public bool Complete {get{lock(gate)return complete;}}
 public string Error {get{lock(gate)return error;}}
 public double Position {get{lock(gate)return Math.Max(0,cursor.AudioTime);}}
 public int Pitch {get{lock(gate)return cursor.Pitch;}}
 public void Start(){lock(gate){clock.Start();worker=new Thread(Loop){IsBackground=true,Name="MIDI sound and vibration"};worker.SetApartmentState(ApartmentState.MTA);worker.Start();}}
 public void TogglePause(){lock(gate){if(stopped||complete)return;if(!paused){clock.Stop();cursor.Silence();paused=true;}else{cursor.Restore();paused=false;clock.Start();}wake.Set();}}
 void Loop(){bool resolution=timeBeginPeriod(1)==0;try{while(true){long target=0;lock(gate){if(stopped)return;if(!paused){cursor.Step(clock.Elapsed.TotalSeconds);if(cursor.Complete){cursor.Silence();complete=true;return;}
   double next=cursor.NextElapsed;double delay=double.IsNaN(next)?.001:Math.Max(0,Math.Min(.01,next-clock.Elapsed.TotalSeconds));target=Stopwatch.GetTimestamp()+(long)Math.Ceiling(delay*Stopwatch.Frequency);
  }}PulseTiming.WaitUntil(target,wake);}}
  catch(Exception ex){lock(gate){error=ex.Message;try{cursor.Silence();}catch{}complete=true;}}
  finally{if(resolution)timeEndPeriod(1);}
 }
 public void Dispose(){lock(gate){if(disposed)return;disposed=true;stopped=true;clock.Stop();wake.Set();}if(worker!=null)worker.Join();try{cursor.Silence();}catch{}finally{if(output!=null)output.Dispose();wake.Dispose();}}
}

static class MidiPlaybackTests {
 sealed class FakeOutput:IMidiOutput {public List<uint> Sent=new List<uint>();public int Resets;public bool Fail,Disposed;public void Send(uint d){if(Fail)throw new Exception("injected MIDI failure");Sent.Add(d);}public void Reset(){Resets++;}public void Dispose(){Disposed=true;}}
 static void Need(bool ok,string text){if(!ok)throw new Exception("MIDI sync: "+text);}
 public static void Run(){
  // A polyphonic note pair with program, sustain and pitch bend across tempo changes.
  byte[] track={0,192,40,0,176,64,127,0,224,1,65,0,144,60,90,0,144,64,70,131,96,255,81,3,15,66,64,131,96,128,60,0,0,128,64,0,0,176,64,0,0,255,47,0};
  var bytes=new List<byte>(new byte[]{77,84,104,100,0,0,0,6,0,0,0,1,1,224,77,84,114,107,0,0,0,(byte)track.Length});bytes.AddRange(track);var song=MidiSong.Parse(bytes.ToArray());
  Need(song.Messages.Count==8,"preserve channel events");Need(Math.Abs(song.Duration-1.5)<1e-8,"tempo map shared by sound and vibration");
  var slices=song.Build(song.Parts[0]);
  foreach(double speed in new[]{.5,1.0,2.0})foreach(double offset in new[]{-.2,0,.2}){
   var output=new FakeOutput();int pitch=-1,starts=0;var cursor=new MidiSyncCursor(song,slices,output,(s,d)=>{pitch=s==null?-1:s.Pitch;if(s!=null)starts++;},speed,offset);
   double lead=Math.Max(0,-offset);cursor.Step(0);
   if(offset<0)Need(output.Sent.Count==0&&pitch==64,"vibration ahead of audio without losing initial note");
   if(offset>0)Need(output.Sent.Count==5&&pitch==-1,"vibration delayed");
   cursor.Step(lead+Math.Max(0,offset)+.1);Need(output.Sent.Count==5&&pitch==64,"polyphony sent, highest note vibrates");
   cursor.Silence();Need(output.Resets==1&&pitch==-1,"pause silences both outputs");int before=output.Sent.Count;cursor.Restore();Need(output.Sent.Count-before==5,"resume state and two held notes, no stale note bursts");
   cursor.Step(lead+Math.Max(0,offset)+.11);Need(pitch==64&&starts==2,"resume vibration");
   cursor.Step(lead+Math.Max(0,offset)+1.5/speed+.01);Need(cursor.Complete&&pitch==-1,"completion waits for delayed vibration");Need(output.Sent[output.Sent.Count-1]==(176u|(64u<<8)),"sustain release preserved");
  }
  // Rest, short notes and delayed UI polling must not leave an old vibration active.
  var rests=new MidiSong{Duration=2};rests.Tones.Add(new MidiTone{Start=.5,End=.6,Pitch=60,Velocity=90});var list=rests.Build(new MidiPart{Track=-1});int last=-2;
  var restCursor=new MidiSyncCursor(rests,list,null,(s,d)=>last=s==null?-1:s.Pitch,1,0);restCursor.Step(0);Need(last==-1,"initial rest");restCursor.Step(.55);Need(last==60,"note starts");restCursor.Step(.9);Need(last==-1,"rest stops note");restCursor.Step(2);Need(restCursor.Complete,"vibration only completion");
  var longSong=new MidiSong{Duration=60};longSong.Tones.Add(new MidiTone{Start=0,End=60,Pitch=60,Velocity=90});longSong.Messages.Add(new MidiMessage{Time=0,Data=144u|(60u<<8)|(90u<<16)});
  using(var started=new AutoResetEvent(false)){
   var output=new FakeOutput();int current=-1;
   using(var player=new MidiPlayback(longSong,longSong.Build(new MidiPart{Track=-1}),output,(s,d)=>{current=s==null?-1:s.Pitch;if(current>=0)started.Set();},1,0)){
    player.Start();Need(started.WaitOne(2000),"worker dispatches both outputs");player.TogglePause();double at=player.Position;int sent=output.Sent.Count;Thread.Sleep(30);
    Need(player.Position==at&&output.Sent.Count==sent&&current==-1,"pause freezes shared clock and silences outputs");
    player.TogglePause();Need(started.WaitOne(2000),"worker resumes vibration");
   }
   Need(current==-1&&output.Disposed,"stop joins worker, silences, closes audio");
   var bad=new FakeOutput{Fail=true};using(var failed=new MidiPlayback(longSong,longSong.Build(new MidiPart{Track=-1}),bad,(s,d)=>{},1,0)){
    failed.Start();var timeout=Stopwatch.StartNew();while(!failed.Complete&&timeout.ElapsedMilliseconds<2000)Thread.Sleep(1);
    Need(failed.Complete&&failed.Error.Contains("injected"),"audio failure is reported and stops playback");
   }
  }
  File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"midi-sync-test-result.txt"),"PASS: channel event preservation, polyphony, program/sustain/pitch bend; shared tempo map; signed offsets at 50/100/200% speed; pause silence; resume held notes/state; delayed completion; initial/final rests; worker start/pause/resume/stop; audio failure cleanup. Fake audio/vibration outputs; physical latency not measured.");
 }
}
