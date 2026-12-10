using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Windows.Forms;

class MidiMotorAssignment {
 public MidiPart Part;public int Motor;
 public MidiMotorAssignment Copy(){return new MidiMotorAssignment{Part=Part,Motor=Motor};}
 public static List<MidiMotorAssignment> Defaults(MidiSong song,bool four){var result=new List<MidiMotorAssignment>();for(int i=1;i<song.Parts.Count;i++)result.Add(new MidiMotorAssignment{Part=song.Parts[i],Motor=(i-1)%(four?4:2)});return result;}
}

interface IMidiVibration {
 void Step(double songTime);void Silence();void Restore();double NextTime {get;}int Pitch {get;}
}

// One owner writes all four motors together, so a rest in one part cannot stop another.
sealed class MidiMotorMixer:IMidiVibration {
 readonly List<MidiSlice>[] lanes=new List<MidiSlice>[4];readonly int[] indices={-1,-1,-1,-1};
 readonly double speed,fraction;readonly int divisor,strength;readonly bool pulse;
 readonly Action<int[]> send;int[] previous;public double NextTime {get;private set;}public int Pitch {get;private set;}
 public MidiMotorMixer(MidiSong song,List<MidiMotorAssignment> assignments,int strength,bool pulse,int divisor,double fraction,double speed,Action<int[]> send){
  this.strength=strength;this.pulse=pulse;this.divisor=divisor;this.fraction=fraction;this.speed=speed;this.send=send;
  for(int motor=0;motor<4;motor++){var routed=new MidiSong{Duration=song.Duration};var keys=new HashSet<int>();foreach(var a in assignments)if(a.Motor==motor)keys.Add(a.Part.Track*16+a.Part.Channel);
   foreach(var n in song.Tones)if(keys.Contains(n.Track*16+n.Channel))routed.Tones.Add(n);
   lanes[motor]=routed.Build(new MidiPart{Track=-1},true);
  }
  NextTime=double.PositiveInfinity;Pitch=-1;
 }
 public void Step(double t){var levels=new int[4];NextTime=double.PositiveInfinity;Pitch=-1;
  for(int m=0;m<4;m++){var list=lanes[m];int index=indices[m];while(index+1<list.Count&&list[index+1].Start<=t)index++;indices[m]=index;
   if(index<0){if(list.Count>0)NextTime=Math.Min(NextTime,list[0].Start);continue;}
   var slice=list[index];if(t>=slice.End)continue;NextTime=Math.Min(NextTime,slice.End);
   if(slice.Pitch<0)continue;Pitch=Math.Max(Pitch,slice.Pitch);int value=(int)(strength*slice.Velocity/127.0);
   if(pulse){double hz=MidiSong.Frequency(slice.Pitch,divisor),seconds=(t-slice.Start)/speed;long edge=PulseTiming.Edge(seconds,hz,fraction);
    if((edge&1)!=0)value=0;NextTime=Math.Min(NextTime,slice.Start+PulseTiming.NextSeconds(edge,hz,fraction)*speed);}
   levels[m]=value;
  }
  bool changed=previous==null;for(int i=0;i<4&&!changed;i++)changed=previous[i]!=levels[i];if(changed){send(levels);previous=levels;}
 }
 public void Silence(){send(new int[4]);previous=null;Pitch=-1;}
 public void Restore(){for(int i=0;i<4;i++)indices[i]=-1;previous=null;}
}

sealed class MidiRoutingDialog:Form {
 readonly DataGridView grid=new DataGridView();readonly CheckBox enabled=new CheckBox();readonly List<MidiMotorAssignment> assignments;
 public bool UseRouting {get{return enabled.Checked;}}
 public List<MidiMotorAssignment> Result {get{var result=new List<MidiMotorAssignment>();for(int i=0;i<assignments.Count;i++){var a=assignments[i].Copy();a.Motor=Array.IndexOf(Options,Convert.ToString(grid.Rows[i].Cells[1].Value))-1;result.Add(a);}return result;}}
 static readonly string[] Options={"振動なし","左モーター","右モーター","左トリガー","右トリガー"};
 public MidiRoutingDialog(MidiSong song,List<MidiMotorAssignment> assignments,bool useRouting,bool four){
  this.assignments=assignments;Text="楽器パートごとのモーター";ClientSize=new Size(770,480);MinimumSize=new Size(650,400);StartPosition=FormStartPosition.CenterParent;Font=new Font("Yu Gothic UI",10);
  enabled.Text="パートごとの割り当てを使う";enabled.Checked=useRouting;enabled.SetBounds(16,12,500,28);Controls.Add(enabled);
  var hint=new Label{Text=four?"トリガーは対応機種のみ。同じモーターに重なった音は、高い音を優先します。":"XInputでは本体の左右のみ使えます。トリガーへの割り当ては変更してください。",AutoSize=false};hint.SetBounds(16,46,735,42);hint.Anchor=AnchorStyles.Top|AnchorStyles.Left|AnchorStyles.Right;Controls.Add(hint);
  grid.SetBounds(16,90,738,320);grid.Anchor=AnchorStyles.Top|AnchorStyles.Left|AnchorStyles.Right|AnchorStyles.Bottom;grid.AllowUserToAddRows=false;grid.AllowUserToDeleteRows=false;grid.AllowUserToOrderColumns=false;grid.RowHeadersVisible=false;grid.AutoSizeColumnsMode=DataGridViewAutoSizeColumnsMode.Fill;grid.BackgroundColor=Color.White;grid.EditMode=DataGridViewEditMode.EditOnEnter;
  grid.Columns.Add(new DataGridViewTextBoxColumn{Name="Part",HeaderText="パート / 曲頭の音色",ReadOnly=true,FillWeight=68});var column=new DataGridViewComboBoxColumn{Name="Motor",HeaderText="担当モーター",FillWeight=32};column.Items.AddRange(Options);grid.Columns.Add(column);
  foreach(var a in assignments){int program=0;double first=double.PositiveInfinity;foreach(var n in song.Tones)if(n.Track==a.Part.Track&&n.Channel==a.Part.Channel)first=Math.Min(first,n.Start);foreach(var msg in song.Messages)if(msg.Time<=first&&(msg.Data&255)==(192|a.Part.Channel))program=(int)(msg.Data>>8)&127;
   grid.Rows.Add(a.Part.Name+(a.Part.Channel==9?" / ドラム":" / 音色 #"+(program+1)),Options[a.Motor+1]);}
  Controls.Add(grid);
  var note=new Label{Text="OFFにすると、メイン画面で選んだ1パートとモーターを使います。",AutoSize=false};note.SetBounds(16,420,560,44);note.Anchor=AnchorStyles.Left|AnchorStyles.Bottom;Controls.Add(note);
  var ok=new Button{Text="適用",DialogResult=DialogResult.OK};ok.SetBounds(570,432,85,32);ok.Anchor=AnchorStyles.Right|AnchorStyles.Bottom;ok.Click+=(s,e)=>grid.EndEdit();Controls.Add(ok);
  var cancel=new Button{Text="取消",DialogResult=DialogResult.Cancel};cancel.SetBounds(667,432,85,32);cancel.Anchor=AnchorStyles.Right|AnchorStyles.Bottom;Controls.Add(cancel);AcceptButton=ok;CancelButton=cancel;
 }
}

static class MidiMotorRoutingTests {
 static void Need(bool v,string text){if(!v)throw new Exception("MIDI routing: "+text);}
 public static void Run(){
  var song=new MidiSong{Duration=2};
  song.Tones.Add(new MidiTone{Track=0,Channel=0,Start=0,End=.5,Pitch=60,Velocity=100});
  song.Tones.Add(new MidiTone{Track=1,Channel=1,Start=.1,End=1,Pitch=67,Velocity=80});
  song.Tones.Add(new MidiTone{Track=2,Channel=9,Start=.2,End=.3,Pitch=36,Velocity=127});
  song.Tones.Add(new MidiTone{Track=3,Channel=3,Start=.15,End=.8,Pitch=72,Velocity=60});
  var routes=new List<MidiMotorAssignment>();for(int i=0;i<4;i++)routes.Add(new MidiMotorAssignment{Part=new MidiPart{Track=i,Channel=i==2?9:i},Motor=i});
  int[] last=null;var mixer=new MidiMotorMixer(song,routes,12700,false,4,.5,1,v=>last=(int[])v.Clone());
  mixer.Step(0);Need(last[0]==10000&&last[1]==0,"left lane starts alone");mixer.Step(.25);Need(last[0]==10000&&last[1]==8000&&last[2]==12700&&last[3]==6000,"four simultaneous parts including drums");
  mixer.Step(.35);Need(last[2]==0&&last[1]==8000&&last[3]==6000,"drum rest preserves other motors");mixer.Step(.6);Need(last[0]==0&&last[1]==8000,"one ending does not silence another");
  mixer.Silence();Need(Array.TrueForAll(last,v=>v==0),"pause/stop clears all motors");mixer.Restore();mixer.Step(.6);Need(last[1]==8000&&last[3]==6000,"resume rebuilds all lanes");mixer.Step(2);Need(Array.TrueForAll(last,v=>v==0),"end clears all lanes");
  routes[1].Motor=0;routes[2].Motor=-1;routes[3].Motor=-1;mixer=new MidiMotorMixer(song,routes,12700,false,4,.5,1,v=>last=v);mixer.Step(.25);Need(last[0]==8000&&last[1]==0&&last[2]==0&&last[3]==0,"shared motor highest-note policy and muted parts");mixer.Step(1.1);Need(last[0]==0,"shared motor releases");
  routes[1].Motor=1;foreach(double speed in new[]{.5,1.0,2.0}){mixer=new MidiMotorMixer(song,routes,12700,true,4,.5,speed,v=>last=v);mixer.Step(.101);double next=mixer.NextTime;Need(next>.101&&next<=.15,"next wake follows earliest motor edge or note boundary");mixer.Step(.105);Need(last[0]==(PulseDriver.Gate(.105/speed,MidiSong.Frequency(60,4),.5)?10000:0)&&last[1]==(PulseDriver.Gate(.005/speed,MidiSong.Frequency(67,4),.5)?8000:0),"independent pulse phase on each motor");}
  Need(MidiMotorAssignment.Defaults(new MidiSong(),false).Count==0,"empty defaults");
  for(int i=0;i<4;i++)routes[i].Motor=i;
  foreach(double speed in new[]{.5,1.0,2.0}){
   last=null;mixer=new MidiMotorMixer(song,routes,12700,false,4,.5,speed,v=>last=v);
   var cursor=new MidiSyncCursor(song,song.Build(new MidiPart{Track=-1}),null,null,speed,.130,mixer);
   cursor.Step(.129);Need(last==null,"130ms offset holds all motors before start");cursor.Step(.130);Need(last[0]==10000&&last[1]==0,"130ms offset starts first lane");
   Need(Math.Abs(cursor.NextElapsed-(.130+.1/speed))<1e-8,"shared clock next onset deadline with 130ms offset");
   cursor.Step(.130+.25/speed);Need(last[0]==10000&&last[1]==8000&&last[2]==12700&&last[3]==6000,"130ms offset applies equally to every motor");
   cursor.Silence();Need(Array.TrueForAll(last,v=>v==0),"routed pause silences all motors");cursor.Restore();cursor.Step(.130+.25/speed);Need(last[2]==12700&&last[3]==6000,"routed resume restores drums and triggers");
   cursor.Step(.130+2/speed+.01);Need(cursor.Complete&&Array.TrueForAll(last,v=>v==0),"routed completion silences all motors");
  }
  var percussion=new MidiSong{Duration=1};percussion.Tones.Add(new MidiTone{Track=0,Channel=9,Start=0,End=.2,Pitch=36,Velocity=127});
  mixer=new MidiMotorMixer(percussion,new List<MidiMotorAssignment>{new MidiMotorAssignment{Part=new MidiPart{Track=0,Channel=9},Motor=0}},12700,false,4,.5,1,v=>last=v);mixer.Step(.1);Need(last[0]==12700,"percussion-only song is routable");
  File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"midi-routing-test-result.txt"),"PASS: simultaneous four-motor parts; drums and percussion-only song; independent note-off/rest; pause/resume/stop; shared-motor highest note; disabled routes; independent pulse phase at 50/100/200% playback; earliest edge deadlines; shared cursor integration with +130ms offset on all four motors at 50/100/200% speed. Fake motor output only.");
 }
}
