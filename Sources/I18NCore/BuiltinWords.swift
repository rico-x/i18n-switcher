// Curated word lists: the core that i18n-dict
// merges into the frequency dictionaries, and the fallback when they are missing.
public enum BuiltinWords {
    public static let english = """
        a ability able about above absent accept access accident account achieve acid across act action active
        activity actor actual actually adapt add added addition address adjust adult advance advice advise afford
        afraid after afternoon again against age ago agree agreement aid aim air alarm album alert all allow almost
        alone along alphabet already also alternative always am amazing among amount an and angry announce annual
        another answer any anybody anyone anything anywhere apart apartment api app appear apple apply appointment
        approve apps are area argue argument around arrange arrival arrive art article artist as ascii ask asked
        aspect assess assignment assist assistant assume at attach attack attempt attend attention attitude audio
        author auto automatic automatically available average avoid awake away awesome baby back background backup bad
        bag balance ball bank bar base bash basic bathroom be beach bean bear beautiful beauty became because become
        bedroom been beer before began begin beginning behind being believe belong below benefit beside besides best
        better between bicycle big bill billion birth bit bite black blame block blog blood blue board body bold bone
        book boolean border boss both bottle bottom bought box boy brain branch bread break breakable breakfast bridge
        brief bright bring broad broken brother brought brown browser brush budget build built bump bus business busy
        but button buy by byte cabinet cable cache cake calendar call called camera camp can can't cancel cannot
        capital captain capture car card care careful carefully carrot carry case cash cat catch cause cd cell center
        century certain chair chance change character charge chars chat cheap check child children choice choose
        church circle citizen city claim class clean clear cli click client climate clock clone close cmd code coffee
        cold college color column come comfort command comment commit common communication community company compare
        competition complaint complete complex computer condition config confirm connect connection consequence
        consider const contain content context continue contract contribute control cook cookie cool copy corner
        correct cost cotton could couldn't count country course cover crash create credit cross crowd culture cup
        current customer cut cycle daily dance danger dangerous dark data database date daughter day days dead deal
        dear debate debt debug decide decision declare decrease decrypt deep default define delete delivery demand
        department depend describe design desk destroy detail dev develop development device did didn't difference
        different difficult dinner direct direction directory discover discuss disk display distance dns do docker
        doctor document does doesn't dog doing dollar domestic don't done door double down download draft draw dream
        dress drink drive driver drop dry during dust each early earth easy eat edge effect effective effort eight
        either electric elephant else email empty enable end engine engineer english enjoy enough enter entry
        environment equal error escape even evening event ever every everybody everyone everything evidence exact
        exactly example exception exe exist exit expect experience explain export express extra extreme eye eyebrow
        eyes face fact fair faith fall false family fan far farm fast father favorite feature feed feel felt few field
        figure file fill film final finance find fine finger finish fire firm first fit five fix flat flight floor
        flower fold folder follow food football for force forest forget form forward found four frame framework free
        fresh friday friend friendly friends from front fruit ftp fuel full fun function funny future game garage
        garden gas general get gets getting gift girl git github gitlab give given glass go goal goes going gold gone
        good goodbye got grade grass great green ground group grow guess guide guitar guy gym had hair half hall hand
        handle hang happen happy hard has hasn't hat hate have haven't having he he's head health healthy hear heart
        heat heavy hello help her here hers hide high hill him himself his history hold holiday home honest hope horse
        hot hotel hour house how however html http https human hundred hungry husband i i'd i'll i'm i've ice id idea
        if image imagine import important improve in include increase indeed independent index industry information
        input inside install instance instead instruction insurance int interest internal internet interview into
        introduce is isn't issue it it'd it'll it's item its jacket january java javascript job join journey joy json
        july jump june just keep key keyboard kick kid kill kind king kitchen knee knew knife know knowledge known
        lamp land language laptop large last late later laugh launch layout leader learn least left legal less let
        let's letter level library license lie life light like limit line link linux lion list listen little live load
        local location lock log lonely long look lose lost loud love lovely low lunch mac machine macos mail main make
        makes making man manage manager manual many map march market match material matter max may maybe me mean means
        measure medical meet member memory menu message method microsoft middle might mile milk million mind minimum
        minute mirror miss model monday money mono month more morning most mother move movement movie ms much museum
        music must my myself name nature near necessary need neighbor net network never new next nice night no nobody
        none normal north note notebook nothing notice november now npm null number nutrition object observe october
        of off offer office officer offline often oh old on once one online only open option or orange order original
        os other our out output outside over own owner pack package page paint pair paper parent park part party pass
        password past path pattern pause pay payment peace pen pencil people perhaps personal phone photo physical
        piano pick picture pid pizza place plan plastic plate play played player please png pocket point police policy
        popular position possible power powershell pr practice prepare present press pretty price print private
        problem process produce product program project protect provide public publish pull purple push put python
        quality question queue quick quickly quiet quite radio rain ram rate reach react read reader reading ready
        real really reason receive recent record red reduce reference regex region release remember remove repeat
        replace reply repo report request research reset resource response rest restart result return review rich ride
        right river road rock role room root round rubber rule run running russian safety said salt same sample
        saturday save saw say scale school science score screen script sdk search seat second secret secure see seed
        seem select send senior sent server service set seven several share she she'd she's ship shipping shirt shop
        short should shouldn't show side sign silver similar simple since sister six size skin sleep slow small smart
        smell smile snow so software solve some somebody someone something sometimes song soon sound source south
        space speak special spring sql square ssh stage stand start state station stay step still stone stop storage
        store storm story strange street strike strong student study style subject success such sugar summer sunday
        support sure surface sweet switch sync system table tag tail take talk task tcp teaching team telephone tell
        temperature ten term test text than thank thanks that that's the their them themselves then theory there
        there's these they they'd they'll they're they've thing things think third this those though thought three
        through ticket tie time tiny title to today together token told tomorrow too took tool top total touch town
        train travel tree trial true trust truth try tuesday tune turn tutorial twelve twenty twice twitter two type
        ui uncle under understand undo unicode union unique unit university unknown until unverifiable up update
        upload url us usb use used useful user using usual usually utf utility uuid vacation value version very video
        view village virtual visible visit vm voice volume vpn wait walk want war warm was wash wasn't watch water way
        we we'd we'll we're we've weather website wednesday week welcome well went were weren't west what what's
        whatever wheel when where whether which while white who who's whole why wifi wild will wind window windows
        winter wire wish with within without woman women won't wonderful wood word work worked worker working workshop
        world worry would wouldn't wrist write writing written wrong xml yaml yard year years yellow yes yesterday yet
        you you'd you'll you're you've young your yours yourself zero zip zone
        """

    public static let russian = """
        а абсолютно август автобус автозамена автозамены автозапуск автокоррекция автомат автоматически автор адрес
        азбука аккаунт аккуратно активный аналог английская английский английским английском андрей апельсин апрель
        архив архивировать атака аэропорт бабушка база банк батон башня бег без безопасность белый берег бесплатно
        библиотека билет более болезнь боль больница больно больше большой большую бот ботинки брак брат брать браузер
        буква буквы бумага бутерброд буфер бухгалтерия был была были было быстро быстрый быт быть бэкап бюджет в важно
        важное важный вам вами вариант варианты вас ваш ваша ваше ваши введение введенный введённый вверх ввести ввод
        вводится вводить ведь вера вернее верно вернуться версия верю вес весело весна вести весь ветка вечер вечера
        вечерний вечность вещи вещь вид видеть вилка вкус вместе вниз внимание внимательно вновь внутри во вовремя
        вода воды возможно возможность вокруг вообще вопрос вопросы ворота восток вот вроде все всё всегда всего всех
        встать встреча встречаться всю вся вторая второй вход вчера вы выбор выбрал выбрать вывод выгрузка выдать
        выделение выделенный выиграть выйти выключить высокий высоко выучить выход выходит выходные выяснить газ гараж
        где герой глава главный гладкий глаз глаза глядеть говорит говорить говорю говорят год года годами годы голова
        голове головой голос город города городе горячие готов готова готовить готово готовы градус гражданин
        грамматика граница график гриб гром громко груз группа грязь гулять да давай давайте давать давно дадим даже
        далее далеко данные данный данных дар дата дать две дверь двигать двое двор дебаг девочка девушка дед декабрь
        дела делает делал делала делали делам делать делаю деле дело делом делось денег день деньги деревня дерево
        десять детали деталь дети детство дефис дешево дёшево диалог диван директор диск дискета дисплей длина длинный
        для до дождь доктор документ документы долго дом дома дорога дорогая дороги дорого дорогой доска достаточно
        доступ друг друга другая другие другим другое дружба друзья друзьям думает думаешь думал думала думать думаю
        дурак дух душа его еда едва единица ее её ёж ёжик ездить ей екатеринбург ел еле ели ёлка ёлки ему если есмь
        ест есть еще ещё жаль жарко ждать ждем ждём жду же желание желать железо желтый жёлтый жена жене женщина
        животное жизнь жить журнал за забывать забыл заголовок задавать заданное задать задача задачи задний заехать
        закладка закон закончил закончить закрывается закрыто закрыть залип залы запас записать запись запрет запрос
        запуск запустить запутался запятая заряд затем затянуть заходи заходить захочет зачем зверь звук здесь
        здоровье здравствуй здравствуйте зеленая зелёная зеленый зелёный земля зима знаем знает знаешь знак знакомый
        знание знать значение значок знаю знают зонт зря и игра играть игрок игры идеальный идеи идет идёт идея иди
        идти иду из известный извини извините изменение изменить измерение изучать изучение иконка или им иметь импорт
        имя иначе инженер иногда инструкция интерес интересно интересный интернет интерфейс информация искать
        исключение исключения исключить использовал использовать исправил исправить исправление исправляет исправь
        история исходный итог итого их ищу июль июнь к кабель кабинет кавычки кадр каждый кажется как какая какие
        каким какой какую камера капс карта карточка касса кататься кафе качество кем клавиатура клавиатуре
        клавиатурой клавиша клавишами клавиши класс клиент ключ книга книги кнопка кнопки когда кого код кодировка
        кодом количество коллеги ком команда команды комната комнаты компания компьютер компьютера кому конвертация
        конец конечно конкретно контакт контекст контроль конфигурация конфиденциальность копировать копия корень
        короткий короче кот которая которого которой котором которую которые который кофе кошка красивая красиво
        красивый краска красный кредит кресло крест крестик кровать кровь кроме круг крупный крыша крючок кто куда
        купил купить курить курс кусок кухня лаг ладно лампа лев левее левый легкий лёгкий легко легче лезть лекция
        лень леон лес лет лететь лето летом ли либо лица лицо личный лишь лог логин ложка ложь локальная локально
        локальном локальный луна луч лучшая лучше лучшего лыжи любая любимый любить люблю любовь любое любой людей
        люди магазин май макс максимум маленькая маленький мало мальчик мама маме мамой март машина машины медленно
        между мелочь меньше меня места место месяц метод метр мечта мешает мешать микрофон минимум минус минут минута
        минуты мир мне много мной мог могло могу могут модель можем может мои мой мокрый молодец молодой молоко момент
        море морем москва мост мотор моя мужчина музыка мы мысль мышь мягкий мясо мяч на набор наверное навыки над
        надпись нажатие нажать нажмите название найти налево нам нами написать напишите направо например напрямую
        народ нас настольный настоящий настроить настройка настройками настройки наступает насчет насчёт наука начала
        начали начало начать наш наша наше наши не небеса небо неверная неверно него недавно нее неё нежный незачем
        неизвестный ней нельзя нем нём немного нему необходимо необычный неплохо неправильно нервный несколько нет
        нету ни никогда никого никто никуда нисколько них ничего но новая нового новое новом новому новую новые новый
        нога нож нормально нормальный ночь ноябрь ну нужен нужна нужно нужное нужны нужный о об обе обед облако обмен
        обмена обновить обновление обработка образ образец обратная обратный обращение обувь обучение общий объект
        объем объём объяснить обычно обязан обязательно огонь огурец одежда одеть один одна однако одни одной ожидание
        ожидаю окей окна окно около окончание окошко октябрь он она они онлайн оно операция опечатка опечатки опция
        опыт опять орёл осень от ответ ответа ответить ответы отдать отдельный отдых открытка открыть откуда отличная
        отлично отличный отмена отменить отменяется отношение отправил отправить отрасль офис офлайн оффлайн очень
        очередь очки ошибка ошибки ошибку ошибся пакет память панель папа папка пара пароли пароль пару паспорт пауза
        первая первое первый перевести перевод переводчик перед передайте передать передача перезагрузка перекладка
        переключается переключатель переключение переключить петербург пиво писал писать письма письмо пицца пишешь
        пишите пишу план планы плата платить платье плечо плохо плохой пляж по повышение погода под поезд поездка
        поехать позвонить поздравляю пока покупатель покупка поле полезно полет полёт полка полная полночь полный
        половина положительный положить поломка получаю получение получить получу полчаса польза пользователь
        пользовательский пользоваться поменять помнить помню помог помогать помоги помогите помощь понедельник
        понимать понравилось понятно понять попробовать попугай популярный пора порой порт портал порядок после
        последнее последний последних последняя послезавтра посмотреть посмотри пост поставить постепенно поступить
        посуда потеплеет поток потолок потом потому потребность похож похоже похожий почему почитать почище почта
        почти поштучно пою правда правило правильная правильно правильный правый праздник практика предложение
        предложения предпочитаю прекрасно прекрасный при приватность привезти привет приветик приветствие приветы
        привычка приглашение пригодится придумать приз приключение приложение приложений приложения применить пример
        примерно примеры примечание принес принять приобрести прислать приходить причина пришел пришёл пришли пришло
        про пробел пробела проверить проверка проверь провод программа программирование программы продажа продать
        проделать продолжать продолжить продукт продукция проект проехать прописные просто просьба против процедура
        процент процесс прочитать прощай прощание публичный пункт путешествие путь пчела пыль пятница пять работа
        работает работал работала работать работаю рабочем рабочий рад рада радио радость раз разве развернуть
        развитие разговор раздел размер разница разные разный район ранний раньше раскладка раскладки раскладкой
        раскладку расскажу рассказ рассказать растет растёт ребенок ребёнок ребята регистр регистра редактор редкий
        режим результат река ремонт республика ресурс решать решение решил решить рис рисовать рисунок робот ровно
        родители родитель роза российская российский россия рост рубли рубль рука руки русская русские русский русским
        русское русском русскую ручное рыба рынок ряд рядом с сад сайт сам сама сами самое самолет самолёт самом самый
        санкт сахар свадьба свежий свет свобода свободно свои свой своя связано связаться связь себе себя север
        сегодня сейчас секрет секунда секунды сенсор сентябрь сервер сервис сердце сертификат серый сеть сетью сил
        силы сильно сильный символ символов символы система системный скажи скажу сказал сказала сказали сказать
        сказка скачать склад сколько скопировать скоро скорость скрипт скрыть скучно следует следующая следующее
        следующий слежка слишком слов слова словарик словарь слово сложнее сложно сложный случай случайно слушать
        слушаю смена сменился сменить смех смог смогла смогу сможет смысл сначала снег снежный снизу снова снять со
        собака собой собрание собрать событие сова совет советую совсем согласен содержание соединение создал создание
        создать солнце соль сомнение сон сообщение сообщения сосед софт сочетание сочетания спасение спасибо спать
        специальный список спокойно спокойной способ справа справка справочник спросил спросить сразу среда среди срок
        ставить ставь стандарт станция старт старый статус статья стекло стена стиль стоит стол столица сторона строго
        строительство строить строй строка строки строчные студент студия суббота суд сумка сумма суп супер сухой
        существует сфера схема счастье счет счёт считать сэкономить сюда сюрприз таблица так такая такие такой там
        твое твой твоя те тебе тебя текст текста тексты текущий телефон телефона тем тема темный тёмный тень теория
        теперь тепло термин тест тестирование тесты тетрадь техника технический тигр тип тире тихий тихо тишина то
        товар тогда того тоже только том тому тот точка точно точность трава транспорт требование трее тренировка трея
        три трубка труд трудно трудный туалет туда туман туризм тут ты тянуть у убедиться убери убрал убрать уважение
        уведомление увидел увидеть увидимся угол угроза удаление удалить удача удачи удачно удобно удобный
        удовольствие уж ужасный уже ужин узел узнал узнать уйти улица улыбка ум уметь умный университет уникальный
        употребление управление уровень урок уснуть успех успешно успею установил установить установка установщик утра
        утренний утро утром ухо участвовать учеба учёба учебник ученик учет учёт учитель учить учиться учусь файл
        файлы факт фамилия февраль ферма фигура фильм финал флаг флешка фон форма формат формула форум фото фотография
        фраза фразы фрукты функция футбол характер хлеб ход ходить хозяйство холод холодно холодный хорошая хорошие
        хороший хорошо хотел хотела хотелось хотеть хотите хотя хочет хочу хранение хранить хром цвет цветок цветы
        целый цель цена центр цикл цирк цифра цифры чай чайник час часа часов часто часть чашка чаще чего чей человек
        чем чему через черная чёрная черный чёрный четверг четыре чинить число чисто чистый читал читатель читать
        читаю что чтобы чувства чувство чудо чужой чуть чья шаг шар шарф шахматы шесть шея шить шкаф школа школы
        школьник шоколад шоссе шрифт шум шума шумный шутка щелкнуть щёлкнуть щенок щетка щётка щит щука экземпляр
        эколог экран эксперимент экспорт электричество элемент эмодзи энергия эта этаж этап эти этим это этого этот
        эту юбка юг юлия юмор юра юрист я яблоко ягода язык языке языки яйца яйцо январь яндекс яркий яркость ясно
        яхта ящик
        """
}
