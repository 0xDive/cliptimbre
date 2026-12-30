from pathlib import Path
import json
import sys
import tempfile
import unittest

try:
    import numpy as np
except ImportError:
    raise unittest.SkipTest("The visual analysis tests require NumPy")

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from clip_context import select_context_clips
from scan_queue import run
from watch_sessions import detect_sessions, select_watches, same_title
from webcam import changes, _align, TARGET
from youtube_visual import _embedded

SETTINGS = dict(mode="youtube", count=30, watch_min=10, watch_before=3, watch_after=8)


def record(origin=0, duration=400, offset=0, source="stream", intervals=((0, 400),)):
    return dict(origin=origin, duration=duration, source=source, offset=offset,
                sessions=[dict(start=a, end=b, scene="Presenter") for a,b in intervals],
                youtube=[], expressions=[])


class WatchTests(unittest.TestCase):
    def test_long_watches_are_not_shorts_even_with_no_voice_or_speech(self):
        item = record(intervals=[(12,320),(328,390)])
        item["youtube"] = [dict(kind="Player pause",at=30),dict(kind="Scene change",at=125)]
        item["expressions"] = [dict(at=31,label="Smile")]
        a,b = select_watches([item],400,SETTINGS)
        self.assertEqual((a[:2],b[:2]),((9,325),(325,398)))
        self.assertEqual(a[3], 1)
        self.assertIn("Player pause@30.000 → Smile@31.000",a[4])
        self.assertFalse(select_watches([item],400,SETTINGS,dict(speech_matches=[])))
        self.assertEqual([b],select_watches([item],400,SETTINGS,dict(speech_matches=[dict(start=330,end=333)])))

    def test_small_trims_can_stay_together_but_not_unrelated_footage(self):
        a,b = record(),record(origin=400,offset=404)
        self.assertEqual(select_watches([a,b],800,SETTINGS)[0][:2],(0,800))
        for change in (dict(offset=505),dict(source="next"),dict(origin=425)):
            rows = select_watches([a,dict(b,**change)],825,SETTINGS)
            self.assertEqual(len(rows),2)
            self.assertLessEqual(rows[0][1],rows[1][0])

    def test_duration_count_and_input_bounds(self):
        watches = record(intervals=[(3,8),(20,150),(155,310)])
        [row] = select_watches([watches],305,dict(SETTINGS,count=1))
        self.assertEqual(row[:2],(17,152))
        self.assertEqual(select_watches([watches],305,SETTINGS)[-1][1],305)
        with self.assertRaises(ValueError):
            select_watches([],1,dict(SETTINGS,watch_min=0))

    def test_gestures_require_a_real_player_and_motion(self):
        motion = [5]*60
        self.assertFalse(detect_sessions(motion,[False]*60,[.74]*60,{0:"Game"},30,2))
        self.assertFalse(detect_sessions([0]*60,[True]*60,[0]*60,{0:"Food"},30,2))
        self.assertFalse(detect_sessions(motion,[True]*60,[0]*60,{0:"Browsing"},30,2))

    def test_same_title_survives_temporary_desktop_and_seek(self):
        icons = [False]*160
        for i in [20,21,22,121,122,123]:
            icons[i]=True
        first = np.arange(100)<40
        second = np.arange(100)>60
        labels = {0:"Browser",16:"Food",65:"Desktop",105:"Presenter",140:"Browsing"}
        pos = [0]*160
        pos[20:23],pos[121:124] = [.91]*3,[.11]*3
        def scan(other):
            return detect_sessions([3]*160,icons,pos,labels,80,2,{20:first,121:other})
        [row] = scan(first)
        self.assertEqual((row["start"],row["end"]), (8,70))
        a,b = scan(second)
        self.assertEqual((a["end"],b["start"]), (32.5,52.5))
        self.assertIsNone(same_title(first,None))

    def test_new_video_while_player_stays_visible(self):
        a = np.arange(100) < 40
        b = np.arange(100) > 60
        titles = {i: (a if i < 100 else b) for i in range(160)}
        rows = detect_sessions([5]*160,[True]*160,[0]*160,{0:"Food",100:"Presenter"},80,2,titles)
        self.assertEqual([(r["start"],r["end"]) for r in rows],[(0,50),(50,80)])

    def test_theater_controls_need_header(self):
        rgb = np.zeros((360,640,3),np.uint8)
        for x in [558,574,590,606,622]:
            rgb[272:275,x-1:x+2] = 224
        self.assertFalse(_embedded(rgb))
        rgb[50:54,25:34]=[245,0,50]
        self.assertTrue(_embedded(rgb))

    def test_queue_without_audio_or_transcript(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            (folder/"samples.json").write_text(json.dumps([record()]))
            plan = [["moments","--duration","400","--highlights","--samples-in",str(folder/"samples.json"),
                     "--auto-edit",json.dumps(SETTINGS),"--output",str(folder/"rows.tsv")]]
            (folder/"plan.json").write_text(json.dumps(plan))
            self.assertEqual(run(folder),0)
            self.assertIn("Watch end@400.000",(folder/"rows.tsv").read_text(encoding="utf-8"))


class WebcamTests(unittest.TestCase):
    def test_expression_needs_a_change_and_persistence(self):
        neutral, smile = np.eye(7)[[4,3]]
        self.assertFalse(list(changes([smile]*10,2)))
        self.assertFalse(list(changes([neutral]*6+[smile,neutral,None],2)))
        self.assertFalse(list(changes([None]*6+[smile]*3,2)))
        [event] = changes([neutral]*6+[smile]*4,2)
        self.assertEqual((event["label"], event["at"]), ("Smile",3))
        self.assertEqual(_align(np.zeros((320,320,3)),TARGET).shape,(1,3,112,112))

    def test_webcam_can_propose_an_ordinary_reaction_without_a_player(self):
        item = record(intervals=[])
        item["expressions"] = [dict(at=12,label="Smile",strength=.88)]
        settings = dict(context=2,seconds=15,lead=5,count=2)
        [row] = select_context_clips([],{},400,settings,[(0,400)],None,[item])
        self.assertIn("Smile",row[4])
        self.assertTrue(row[0] <= 12 < row[1])
        settings["context"] = 5
        self.assertFalse(select_context_clips([],{},400,settings,[(0,400)],None,[item]))

    def test_silent_facial_reply_is_linked_only_after_a_change(self):
        item = record(intervals=((20,48),))
        item["youtube"] = [dict(kind="Scene change",at=25,end=30,scene="Presenter")]
        def scan(t, voice=None):
            item["expressions"] = [dict(at=t,label="Smile",strength=.88)]
            opts = dict(context=5,seconds=15,lead=10,count=2)
            return select_context_clips([],{},400,opts,[(0,400)],voice,[item])
        self.assertFalse(scan(24))
        self.assertFalse(scan(35))
        self.assertFalse(scan(26,dict(speech_matches=[])))
        [row] = scan(26)
        self.assertIn("Scene change@25.000 → Smile@26.000",row[4])
        self.assertTrue(20 <= row[0] <= 25 < 26 < row[1] <= 48)

    def test_ordered_scene_pause_reply_and_expression_with_timeline_offset(self):
        item = record(origin=100)
        item["youtube"] = [dict(kind="Scene change",at=12,end=16,scene="Food"),
                           dict(kind="Player pause",at=18,end=24,scene="Presenter")]
        item["expressions"] = [dict(at=19.5,label="Smile",strength=.8)]
        opts = dict(context=5,seconds=25,lead=12,count=2)
        report = {"words":[(118.4,119,"Вот"),(119,120,"это поворот!"),(120,121,"И правда.")]}
        [row] = select_context_clips([],report,500,opts,[(0,500)],None,[item])
        self.assertIn("Scene change@112.000 → Player pause@118.000 → Speech@118.400 → Smile@119.500",row[4])
        self.assertTrue(row[0] <= 112 < 121 <= row[1])
