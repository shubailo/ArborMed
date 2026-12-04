# Hallgatói próba · A veseműködés kórélettana

A próba azt méri, hogy a hallgató a gyakorlás végén meg tudja-e nevezni, mit érdemes átismételnie, és önállóan el tudja-e indítani a következő kört. A vizsgált témakör az ArborMedben a `renal-system` (angolul *Renal system*).

## Előkészítés

- A kijelölt tesztkörnyezet webes felülete és API-ja ugyanahhoz a kiadáshoz tartozzon. Az API készenléte a kiadáshoz tartozó adatbázismigrációkat is ellenőrzi. A lépéseket a [kiadási útmutató](../../README.MD#deployment) ismerteti.
- Legyenek friss hallgatói tesztfiókok mindkét nyelvhez. A [vesefiziológiai kérdéssorból](../../services/backend/src/data/questions/nephrology_new_batch7_physiology.json) hét első szintű, magyarul és angolul is elérhető kérdés került a [próba kérdésfájljába](../../data/question_batches/arbormed-renal-pilot-questions.csv). Üres tesztkörnyezetben a fájlt egyszer töltsd fel az adminfelület kötegelt kérdésimportjával, és ellenőrizd a hét sikeres sort. Az előpróbát a **Tárgyak / Subjects → Pathophysiology → A veseműködés kórélettana / Renal system** útvonalról indítsd mindkét nyelven.
- Ha EKG-esetet is bevonsz a próbába, készíts elő két esetet az [EKG-előpróba](#ekg-előpróba) szerint.
- Ha a hallgató minden kérdésre helyesen válaszol, jegyezd fel, hogy megérti-e a további gyakorlásra szóló ajánlást. Az ismétlési út külön is megfigyelhető egy tesztfiókkal, amelyben már van mentett, ismétlendő válasz.

Helyi próbán a résztvevők egymás után használhatják a tesztgépet, külön tesztfiókokkal. Két résztvevő között jelentkezz ki. Az új belépést vizsgáló lépésben ugyanaz a résztvevő térjen vissza a saját tesztfiókjába.

Ha a gyakorlás közben megszakad a kapcsolat, az összefoglaló jelzi a szinkronizálásra váró válaszokat. Az új belépés ellenőrzése előtt várd meg, amíg az összefoglalóban megjelenik a mentett eredmény.

## Feladat a hallgatónak

| Magyarul | English |
|---|---|
| Kezdj gyakorlást **A veseműködés kórélettana** témakörben, és válaszolj néhány kérdésre. | Start a **Renal system** practice session and answer a few questions. |
| Fejezd be a gyakorlást. Mondd el, mit gyakorolnál még, és a képernyő melyik része alapján döntöttél így. | Finish the session. Tell us what you would practice next and what on the screen led you to that choice. |
| Indítsd el a következő lépést. Ezután jelentkezz be újra, és keresd meg, hol folytatnád a gyakorlást. | Start the next step. Then sign in again and find where you would continue practicing. |

## Mit érdemes feljegyezni

Az utolsó kérdés visszajelzése után, az összefoglaló megnyitása előtt kérdezd meg, mit gyakorolna legközelebb és miért. Az összefoglaló után tegyél fel ugyanilyen nyitott kérdést, és jegyezd fel, miben lett pontosabb a válasz. Hagyd, hogy a hallgató maga találja meg az indítógombot.

| Résztvevő kódja és nyelv | Tervezett következő lépés az összefoglaló előtt | Következő lépés az összefoglaló után és indoka | Mit nyitott meg a gomb? | Mit ajánlott az alkalmazás új belépés után? |
|---|---|---|---|---|
| | | | | |

A hibás válasz utáni célzott ajánlással annak a kérdésnek kell megnyílnia, amelyik ismétlésre vár. Ha a hallgató kijavította az utolsó mentett hibát, új belépés után a témakör további gyakorlása jelenik meg. A kiterjesztésről az alapján lehet dönteni, hogy mindkét nyelven érthető volt-e az ajánlás, és hol kellett segítség az indításhoz vagy a folytatáshoz.

## EKG-előpróba

A [példatár](../../services/backend/data/ecg_cases.json) 2. és 3. esetéhez tartozó felvétellel és értékelési kulccsal készíts két gyakorlóesetet a tesztkörnyezetben. Az EKG-szerkesztő angol kórelőzménymezőjébe kerüljön a példatár eredeti szövege, a magyar mezőbe az alábbi fordítás.

| Eset | Kórelőzmény magyarul |
|---|---|
| 2. | Egy 60 éves férfi terhelésre jelentkező, nehezen körülírható, középen érzett mellkasi fájdalom miatt jelentkezett járóbeteg-vizsgálatra. Nyugalomban soha nem volt fájdalma. Mit mutat az EKG, és mi lenne a következő lépés? |
| 3. | Egy 80 éves nő, akinek korábban többször volt szédüléses rosszulléte, elesett és csípőtáji törést szenvedett. Lassú pulzust észleltek nála, ekkor készült az EKG. A sebészek mielőbb megoperálnák, az aneszteziológusnak azonban aggályai vannak. Mit mutat az EKG, és mi a teendő? |

Mindkét nyelven ellenőrizd, hogy a kórelőzmény és a felvétel megjelenik. Egy hibás diagnózis után jelentkezz be újra, indítsd el az ajánlott ismétlést, és javítsd a diagnózist. Az értékelés jelezze a javítást, a következő ajánlás pedig nyissa meg a másik esetet. A diagnózis és az EKG-leletek értékelése mindkét nyelven elérhető. A példatár klinikai teendőkről szóló szabad szövege angol nyelvű.

Helyes diagnózis és eltérő lelet esetén kérdezd meg, mit ellenőrizne újra a hallgató. Jegyezd fel, hogy megtalálta-e az átismétlendő leleteket és el tudta-e mondani, mit jelez a képernyő alján látható gyakorlási pontszám.
