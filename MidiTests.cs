using System;
using System.IO;
using System.Collections.Generic;
static class MidiTests {
 static byte[] FileBytes(int format,params byte[][] tracks){var b=new List<byte>(new byte[]{77,84,104,100,0,0,0,6,0,(byte)format,0,(byte)tracks.Length,1,224});foreach(var t in tracks){b.AddRange(new byte[]{77,84,114,107,0,0,(byte)(t.Length>>8),(byte)t.Length});b.AddRange(t);}return b.ToArray();}
 static void Check(bool v,string reason){if(!v)throw new Exception("MIDI test: "+reason);}
 public static void Run(){
  // 480 ticks = quarter note. Tempo changes from 120 to 60 BPM at tick 480.
  byte[] tempo={0,255,81,3,7,161,32,131,96,255,81,3,15,66,64,131,96,255,47,0};
  // Two overlapping notes, running status for second note-on and its zero-velocity off.
  byte[] notes={0,144,60,100,129,112,64,80,129,112,60,0,131,96,64,0,0,255,47,0};
  var song=MidiSong.Parse(FileBytes(1,tempo,notes));Check(song.Tones.Count==2,"format1/running status/velocity-zero off");Check(Math.Abs(song.Duration-1.5)<1e-8,"tempo map duration");var slices=song.Build(song.Parts[0]);Check(slices.Count==3&&slices[0].Pitch==60&&slices[1].Pitch==64&&slices[2].Pitch==64,"highest-note selection");Check(Math.Abs(slices[0].End-.25)<1e-8&&Math.Abs(slices[2].End-1.5)<1e-8,"note timing across tempo change");Check(MidiSong.NoteName(61)=="C#4"&&Math.Abs(MidiSong.Frequency(69,1)-440)<1e-8,"chromatic notes");
  byte[] one={0,153,36,100,0,144,61,100,131,96,128,61,0,0,137,36,0,0,255,47,0};var s0=MidiSong.Parse(FileBytes(0,one));Check(s0.Parts.Count==3,"channel separation");Check(s0.Build(s0.Parts[0])[0].Pitch==61,"drum exclusion");Check(Math.Abs(s0.Duration-.5)<1e-8,"default tempo");
  byte[] sysex={0,240,2,1,247,0,144,60,100,131,96,128,60,0,0,255,47,0};Check(MidiSong.Parse(FileBytes(0,sysex)).Tones.Count==1,"sysex skip");
  var overlap=new MidiSong();overlap.Tones.Add(new MidiTone{Start=.5,End=2,Pitch=60,Velocity=100});overlap.Tones.Add(new MidiTone{Start=1,End=1.5,Pitch=72,Velocity=100});var line=overlap.Build(new MidiPart{Track=-1});Check(line.Count==4&&line[0].Pitch==-1&&line[1].Pitch==60&&line[2].Pitch==72&&line[3].Pitch==60,"rest and lower-note resume");
  var invalid=new List<byte[]>();invalid.Add(new byte[0]);invalid.Add(FileBytes(2,notes));var smpte=FileBytes(0,notes);smpte[12]=255;invalid.Add(smpte);var truncated=FileBytes(0,notes);Array.Resize(ref truncated,truncated.Length-1);invalid.Add(truncated);invalid.Add(FileBytes(0,new byte[]{0,60,100,0,255,47,0}));invalid.Add(FileBytes(0,new byte[]{0,255,81,3,0,0,0,0,255,47,0}));foreach(var bytes in invalid){bool rejected=false;try{MidiSong.Parse(bytes);}catch{rejected=true;}Check(rejected,"invalid input accepted");}
  File.WriteAllBytes(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"MIDI-demo.mid"),FileBytes(1,tempo,notes));
  File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"midi-test-result.txt"),"PASS: SMF 0/1; tempo changes; running status; zero-velocity note-off; rests; overlapping notes; part/channel selection; drum exclusion; SysEx; chromatic pitch; malformed/truncated files; unsupported formats");
 }
}
