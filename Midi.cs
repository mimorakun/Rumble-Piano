using System;
using System.IO;
using System.Text;
using System.Collections.Generic;

class MidiTone {public double Start,End;public int Pitch,Velocity,Track,Channel;}
class MidiSlice {public double Start,End;public int Pitch,Velocity;}
class MidiPart {public string Name;public int Track,Channel;public override string ToString(){return Name;}}
class MidiSong {
 class Event {public long Tick;public int Order,Track,Channel,Pitch,Velocity,Tempo;public bool On;public double Time;public uint Message;}
 public List<MidiMessage> Messages=new List<MidiMessage>();public List<MidiTone> Tones=new List<MidiTone>();public List<MidiPart> Parts=new List<MidiPart>();public double Duration;
 static int Read(byte[] b,ref int p,int end){if(p>=end)throw new Exception("MIDIデータが途中で切れています。");return b[p++];}
 static int Number(byte[] b,ref int p,int end,int n){int v=0;for(int i=0;i<n;i++)v=checked(v*256+Read(b,ref p,end));return v;}
 static int Var(byte[] b,ref int p,int end){int v=0;for(int i=0;i<4;i++){int x=Read(b,ref p,end);v=(v<<7)|(x&127);if(x<128)return v;}throw new Exception("MIDIの可変長数値が不正です。");}
 static void Need(bool condition,string text){if(!condition)throw new Exception(text);}
 public static MidiSong Load(string path){var f=new FileInfo(path);Need(f.Length<=16*1024*1024,"MIDIは16MB以内にしてください。");return Parse(File.ReadAllBytes(path));}
 public static MidiSong Parse(byte[] b){
  int p=0;Need(b.Length>=14&&Encoding.ASCII.GetString(b,0,4)=="MThd","標準MIDIファイル（.mid / .midi）を選んでください。");p=4;int len=Number(b,ref p,b.Length,4);Need(len>=6&&len<=b.Length-8,"MIDIヘッダーが不正です。");int format=Number(b,ref p,b.Length,2),tracks=Number(b,ref p,b.Length,2),division=Number(b,ref p,b.Length,2);Need(format==0||format==1,"MIDI形式0 / 1に対応しています。形式2は未対応です。");Need(tracks>0&&tracks<=256&&(format!=0||tracks==1),"トラック数が不正です（上限256）。");Need((division&32768)==0&&division>0,"SMPTE時間形式は未対応です。PPQN形式で保存してください。");p=8+len;
  var events=new List<Event>();var names=new string[tracks];int order=0;long lastTick=0;
  for(int tr=0;tr<tracks;tr++){
   Need(p<=b.Length-8&&Encoding.ASCII.GetString(b,p,4)=="MTrk","MIDIトラックが見つかりません。");p+=4;int size=Number(b,ref p,b.Length,4);Need(size>=0&&size<=b.Length-p,"MIDIトラックの長さが不正です。");int end=p+size,running=0;long tick=0;bool ended=false;
   while(p<end){Need(++order<=500000,"MIDIイベントが多すぎます（上限50万）。");tick=checked(tick+Var(b,ref p,end));int s=Read(b,ref p,end);if(s<128){Need(running!=0,"ランニングステータスが不正です。");p--;s=running;}
    if(s==255){int type=Read(b,ref p,end),n=Var(b,ref p,end);Need(n<=end-p,"MIDIメタイベントが不正です。");if(type==81){Need(n==3,"テンポ情報が不正です。");int q=p,t=Number(b,ref q,end,3);Need(t>0,"テンポは0にできません。");events.Add(new Event{Tick=tick,Order=order,Tempo=t});}if(type==3)names[tr]=Encoding.UTF8.GetString(b,p,n).Replace('\0',' ');p+=n;if(type==47){Need(n==0,"トラック終端が不正です。");ended=true;break;}continue;}
    if(s==240||s==247){running=0;int n=Var(b,ref p,end);Need(n<=end-p,"SysExイベントが不正です。");p+=n;continue;}
    Need(s>=128&&s<240,"対応しないMIDIイベントです。");running=s;int a=Read(b,ref p,end),kind=s&240,ch=s&15;int v=(kind==192||kind==208)?0:Read(b,ref p,end);Need(a<128&&v<128,"MIDIデータ値が不正です。");events.Add(new Event{Message=(uint)(s|(a<<8)|(v<<16)),Tick=tick,Order=order,Track=tr,Channel=ch,Pitch=a,Velocity=v,On=kind==144&&v>0});
   }
   Need(ended,"MIDIのトラック終端がありません。");lastTick=Math.Max(lastTick,tick);p=end;
  }
  events.Sort((a,c)=>a.Tick!=c.Tick?a.Tick.CompareTo(c.Tick):a.Order.CompareTo(c.Order));double seconds=0;long previous=0;int tempo=500000;
  var song=new MidiSong();var pending=new Dictionary<int,Queue<Event>>();
  foreach(var e in events){seconds+=(e.Tick-previous)*(double)tempo/division/1000000;previous=e.Tick;e.Time=seconds;if(e.Tempo>0){tempo=e.Tempo;continue;}song.Messages.Add(new MidiMessage{Time=e.Time,Data=e.Message});if((e.Message&240)!=128&&(e.Message&240)!=144)continue;int key=(e.Track*16+e.Channel)*128+e.Pitch;Queue<Event> queue;if(!pending.TryGetValue(key,out queue)){queue=new Queue<Event>();pending[key]=queue;}if(e.On)queue.Enqueue(e);else if(queue.Count>0){var on=queue.Dequeue();if(e.Time>on.Time)song.Tones.Add(new MidiTone{Start=on.Time,End=e.Time,Pitch=e.Pitch,Velocity=on.Velocity,Track=e.Track,Channel=e.Channel});}}
  song.Duration=seconds+(lastTick-previous)*(double)tempo/division/1000000;Need(song.Duration<=7200,"2時間を超えるMIDIは未対応です。");foreach(var queue in pending.Values)foreach(var on in queue)if(song.Duration>on.Time)song.Tones.Add(new MidiTone{Start=on.Time,End=song.Duration,Pitch=on.Pitch,Velocity=on.Velocity,Track=on.Track,Channel=on.Channel});
  Need(song.Tones.Count>0,"演奏できるノートがありません。");song.Parts.Add(new MidiPart{Name="全パート（ドラム除外 / 高音優先）",Track=-1,Channel=-1});var seen=new HashSet<int>();foreach(var n in song.Tones){int key=n.Track*16+n.Channel;if(seen.Add(key))song.Parts.Add(new MidiPart{Name="Tr "+(n.Track+1)+" / Ch "+(n.Channel+1)+" "+(names[n.Track]??"")+(n.Channel==9?" [ドラム]":""),Track=n.Track,Channel=n.Channel});}return song;
 }
 class Edge {public double Time;public MidiTone Tone;public int Delta;}
 public List<MidiSlice> Build(MidiPart part,bool includeDrums=false){var edges=new List<Edge>();foreach(var n in Tones)if(part.Track<0?(includeDrums||n.Channel!=9):n.Track==part.Track&&n.Channel==part.Channel){edges.Add(new Edge{Time=n.Start,Tone=n,Delta=1});edges.Add(new Edge{Time=n.End,Tone=n,Delta=-1});}edges.Sort((a,b)=>a.Time.CompareTo(b.Time));var result=new List<MidiSlice>();var active=new List<MidiTone>[128];for(int k=0;k<128;k++)active[k]=new List<MidiTone>();double previous=0;int pos=0;
  while(pos<edges.Count){double t=edges[pos].Time;if(t>previous){int pitch=127;while(pitch>=0&&active[pitch].Count==0)pitch--;int vel=pitch<0?0:active[pitch][active[pitch].Count-1].Velocity;result.Add(new MidiSlice{Start=previous,End=t,Pitch=pitch,Velocity=vel});}while(pos<edges.Count&&edges[pos].Time==t){var e=edges[pos++];if(e.Delta>0)active[e.Tone.Pitch].Add(e.Tone);else active[e.Tone.Pitch].Remove(e.Tone);}previous=t;}
  if(previous<Duration)result.Add(new MidiSlice{Start=previous,End=Duration,Pitch=-1,Velocity=0});return result;
 }
 public static double Frequency(int note,int divisor){return 440*Math.Pow(2,(note-69)/12.0)/divisor;}
 public static string NoteName(int note){string[] names={"C","C#","D","D#","E","F","F#","G","G#","A","A#","B"};return names[note%12]+(note/12-1);}
}
