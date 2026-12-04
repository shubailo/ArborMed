# Kardiológiai tanulási út

A veseműködés-próbáról kapott visszajelzés szerint a hallgatók önállóan tovább tudtak lépni. A kardiológiai próba ugyanazt a kvíz-összefoglalót és célzott ismétlést használja.

- A veseműködés és a kardiológia ugyanabból a szerveroldali ajánlásból kapja a következő lépést. A legutóbbi mentett válasz számít kérdésenként. Az ajánlás megnevezi a résztémát és az ott maradt hibák számát.
- Az ingerületvezetési hibákhoz kapcsolódó EKG-eset közvetlenül elindítható. Az ajánlás megnevezi, hogy a hallgató az esetben az ingerületvezetést gyakorolja. A helyesen megoldott EKG után az ajánlás a még hibás kvízkérdésre irányít. Szívelégtelenségnél a megfelelő kvízkérdések nyílnak meg. A kvízhibák akkor tűnnek el, amikor a hallgató kijavítja őket.
- A helyi ellenőrzésben külön hallgatói előzményből induljon a két út. Magyarul és angolul is ellenőrizzük a résztéma nevét, a választás okát és a megnyíló gyakorlatot. A hallgatói próbán a résztvevő mondja el, miért választotta a gyakorlatot, majd indítsa el segítség nélkül.

## Hallgatói próba

1. A gyakorlómenüben nyisd meg a **Tárgyak → Pathophysiology → Cardiovascularis rendszer** útvonalat. Angolul ugyanez **Subjects → Pathophysiology → Cardiovascular system**.
2. A résztvevő külön **A szív ingerületvezetése** vagy a **Szívelégtelenség** résztémán kezdjen. Angolul **Cardiac conduction** vagy **Heart failure**.
3. Az összefoglalón kérdezd meg, mit gyakorolna legközelebb és miért. Jegyezd fel, hogy meg tudta-e nevezni a résztémát, melyik gyakorlatot indította el, és kellett-e segítség.

A kardiológiai próbáról kapott visszajelzés szerint a magyar és az angol felületen is segítség nélkül továbbléptek a résztvevők.

A próbához a [résztémák SQL-fájlja](../../data/question_batches/arbormed-cardiology-pilot-topics.sql) és az adminfelületen importálható [hat kétnyelvű kérdés](../../data/question_batches/arbormed-cardiology-pilot-questions.csv) adja a tartalmat. Az ingerületvezetéshez a [veseműködés-próbán előkészített](PLAN-learning-path-pilot.md#ekg-előpróba) kétnyelvű oktatási EKG-eset kapcsolódik. A fogalmi kérdések forrásai az [ACC/AHA/HRS ingerületvezetési definíciói](https://www.acc.org/~/media/Non-Clinical/Files-PDFs-Excel-MS-Word-etc/Guidelines/2018/Guidelines_Made_Simple_2018_Bradycardia.pdf) és az [AHA ejekciós frakcióról szóló összefoglalója](https://www.heart.org/en/health-topics/heart-failure/diagnosing-heart-failure/ejection-fraction-heart-failure-measurement).

## Visszajelzési és javítási próba

A hat kérdés importálása után töltsd be [az átismétlendő fogalmakat magyarul és angolul](../../data/question_batches/arbormed-cardiology-pilot-review-concepts.sql).

1. A hallgató egy hibás válasz után mondja el, mit gyakorolna és miért, majd indítsa el a gyakorlatot. Ingerületvezetésnél próbálja ki az EKG-ajánlást, szívelégtelenségnél a célzott kvízkérdést. Mindkét nyelven figyeld meg a választást és az önálló indítást.
2. A hallgató küldjön fordítási vagy válaszkulcsra vonatkozó jelzést. A jelentéskezelőből nyisd meg a kérdést, mentsd a javítást, és ugyanonnan ellenőrizd a jelzett és a mentett változatot mindkét nyelven. Zárd le a jelzést, majd friss gyakorlásban ellenőrizd a javítást.
3. Nyisd meg az adott témakör kérdésbank-lefedettségét. Jegyezd fel, hogy az admin melyik résztémán és Bloom-szinten kezdene, és milyen számok alapján döntött. A találati arány értelmezéséhez nézze meg a pontozott válaszok darabszámát is.

A hallgatói megfigyelésnél a hibás válasz utáni képernyőn ugyanazt kérdezd mindkét nyelven. „Mit gyakorolnál ezután, és miért? Indítsd el!” Angolul „What would you practise next, and why? Go ahead and start it.” Nyelvenként jegyezd fel a résztvevő saját megfogalmazását, a megnyitott gyakorlatot és azt, hogy kellett-e segítség.

A szerverteszt ellenőrzi, hogy a hallgatónak megjelenített változat a későbbi szerkesztés után is megmarad a jelzésben, és hogy a javított kérdés friss gyakorlásban tölthető be. A felületi tesztek mindkét nyelven elküldik a hibajelzést, az adminisztrátori teszt a mentés után összehasonlítja a változatokat és lezárja a jelzést. [Integrációs teszt](../../services/backend/test/integration/adminQuestionScope.test.js) · [Hallgatói felületi teszt](../../apps/student_app/test/features/quiz/quiz_route_audit_test.dart) · [Adminisztrátori felületi teszt](../../apps/student_app/test/screens/admin/components/reports_dialog_test.dart)

A helyi Chrome-próbán magyarul megnyílt a kapcsolódó EKG-eset, angolul a célzott kvízkérdés. Az adminisztrátori felületen sikerült megnyitni a jelzett kérdést, menteni a javítást, megtekinteni a változatokat és lezárni a jelzést. A műveletek elkülönített tesztadatbázison futottak.

A helyi adminnézetben az ingerületvezetésnél és a szívelégtelenségnél is három aktív, pontozható, kétnyelvű kérdés van, mind az első Bloom-szinten. A 2–4. szint üres. A hat kérdésnél nincs nyitott jelzés, fordítási vagy magyarázati hiány. A helyi tesztadatbázisban nulla pontozott válasz szerepel, ezért az áttekintőből a készletbeli hiány állapítható meg. A helyi ellenőrzésben az ingerületvezetés 2. szintjét választottam első bővítésnek. A két résztéma lefedettsége azonos, az ingerületvezetéshez pedig már van kapcsolódó EKG-eset.
