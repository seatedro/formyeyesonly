/* Following a recording: which word is read out now, and where a word is read out. The rules of
   book_host.h hold here too. book.h, written by the compiler, has every function and struct.

   Making one
   - A book that brings its own narration needs nothing else: book_sync_narration. Its audio files are in
     the EPUB, for book_resource, and a track's name in the summary is the file's path there. BOOK_MISSING
     means the book has none.
   - For a separate audiobook the app runs speech recognition and passes what was heard to book_sync_align.
     Aligning takes well under a second for a long novel, so do it again whenever more has been heard.
     Files can be missing, in any order, and hold credits or other things.
   - The result refers to the book by section and by byte in the chapter's text, like highlights do, so no
     setting or window size changes it.

   What was heard, as JSON. Times are in milliseconds from the start of each file:
     {"version":1,"recogniser":"Apple SpeechTranscriber","language":"en-GB","tracks":[
       {"name":"01.mp3","duration":284000,"words":["It","is","a truth"],"starts":[9900,10100,10300],"ends":[10050,10250,10900]}]}
   Add "pauses_in_words":true if the recogniser leaves no gaps and counts a pause as part of the word after
   it, as Apple's does. Starts are then worked out from the ends. Leave it out for others, or it does harm.
   A track is one audio file. An M4B with chapters is one track. An entry of "words" may hold a phrase if
   that is how it was timed. Keep this JSON: it is all that took long to make, and aligning from it again
   repairs a sync when book_sync_fits says that a chapter's text has changed.

   Whether it is the right recording
   - `verdict` in the summary is "good", "loose" or "none", and `agreement` the percentage behind it.
     "loose" is mostly another translation: the page would follow in fits and starts, so ask before using it.
     "none" is another book or language. Right recordings reached 91 or more in tests and other translations
     30 at most. A recogniser that gets half of the words wrong gives "loose" too.
   - Stretches that aren't in the book at all don't lower it. Compare `in_book` with `heard` of each track to
     see how much of a file they are.

   Using one
   - While playing, call book_sync_spoken with the player's time and set a timer for `until`.
     Mark start..end with book_range_boxes. Below a confidence of 50 the time was worked out from the words
     around it, so mark the sentence instead. If `known` is 0, nothing in the book matches what is being
     said: leave the page alone.
   - To play from a tapped word, pass its offset to book_sync_moment. If `known` is 0 the word is not in the
     recording, and the answer is the next one that is.
   - Save what book_sync_save gives beside the book's other data. The EPUB and the audio never change. */
#ifndef BOOK_SYNC_H
#define BOOK_SYNC_H

#include "book_host.h"

/* book_cabi_Spoken.until when nothing more changes in this file. */
#define BOOK_SYNC_NEVER UINT32_MAX

#endif
