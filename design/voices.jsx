const ink = defineVars("Тема", {
  sheet: "#FFFFFF", group: "#F7F7F8", button: "#E5E5E7", line: "#E7E7E9",
  text: "#202022", note: "#58585B", danger: "#B32224", dangerFill: "#BD2729"
}, {mode:"Светлая"})
const night = defineMode(ink, "Тёмная", {
  sheet: "#1E1E1F", group: "#29292A", button: "#404042", line: "#39393B",
  text: "#F4F4F5", note: "#C2C2C6", danger: "#FF948B", dangerFill: "#BF292D"
})
const font = "SF Pro"
const label = (value, bold=false) =>
  <Text font={font} size={13} weight={bold?600:400} lineHeight={18} color={ink.text}>{value}</Text>
const button = (value, danger=false) =>
  <Frame name={value} flex="row" w="hug" h={24} items="center" px={12} rounded={6} bg={ink.button}>
    <Text font={font} size={13} lineHeight={18} color={danger?ink.danger:ink.text}>{value}</Text>
  </Frame>
const separator = () => <Frame name="Разделитель" w="fill" h={1} bg={ink.line}/>
const section = (title, rows, action) =>
  <Frame name={title} flex="col" gap={8} w="fill" h="hug">
    <Frame name="Заголовок" w="fill" h="hug" flex="row" items="center" px={10}>
      <Frame w="fill" h="hug" flex="row">{label(title,true)}</Frame>
      {action}
    </Frame>
    <Frame name="Группа" flex="col" w="fill" h="hug" p={10} gap={10} rounded={11} bg={ink.group}>
      {rows}
    </Frame>
  </Frame>
const note = value =>
  <Text font={font} size={13} lineHeight={18} color={ink.note} w="fill">{value}</Text>
return <>
  <Component name="Карточка голоса" w={514} h="hug" flex="col" p={20} gap={28} bg={ink.sheet}>
    {section("Аня",[
      <Frame name="Имя" flex="row" w="fill" h={26} items="center" gap={12}>
        <Frame w="fill" h="hug" flex="row">{label("Имя")}</Frame>
        <Frame name="Поле" flex="row" w={248} h={25} px={7} justify="end" items="center"
               rounded={6} bg={ink.sheet} stroke={ink.line}>{label("Аня")}</Frame>
      </Frame>,
      button("Переименовать"),separator(),
      <Frame name="Слияние" w="hug" h={24} px={12} flex="row" gap={10} items="center">
        {label("Объединить с голосом")}
        <Vector name="Меню" w={9} h={5} d="M0 0L4.5 5L9 0" stroke={ink.text} strokeWidth={1.4} strokeCap="round"/>
      </Frame>
    ],button("Удалить голос…",true))}
    {section("Эталон 1 с",[button("Слушать: Системный звук · 0:05"),separator(),button("Пересчитать отпечаток")])}
    {section("Связанные звонки",[button("15 нояб. 2023 г., 01:13")])}
  </Component>
  <Component name="Подтверждение" w={344} h="hug" flex="col" p={20} gap={12} rounded={18} bg={ink.sheet}>
    <Text font={font} size={15} weight={600} lineHeight={20} color={ink.text}>Удалить голос «Аня»?</Text>
    {label("Эталоны: 1  ·  Связанные звонки: 1")}
    {note("Карточка и эталоны будут удалены. В расшифровках вместо имени появится номер собеседника.")}
    {note("Задачи потеряют связь с голосом. Статусы задач, записи и текст звонков сохранятся.")}
    <Frame name="Действия" flex="row" w="fill" h={32} items="center" gap={10}>
      {["Отмена","Удалить голос"].map((value,i) =>
        <Frame name={value} w="fill" h={30} rounded={8} flex="row" items="center" justify="center" bg={i?ink.dangerFill:ink.button}>
          <Text font={font} size={13} weight={500} color={i?"#FFFFFF":ink.text}>{value}</Text>
        </Frame>
      )}
    </Frame>
  </Component>
  <Component name="Связанные голоса" flex="col" w={514} h="hug" p={20} bg={ink.sheet} gap={8}>
    {section("Аня",[note("Чтобы удалить голос, сначала отмените слияние с «Елена»."),button("Отменить слияние")])}
  </Component>
  <Frame name="Удаление голоса" x={0} y={620} w="hug" h="hug" flex="row" gap={20} p={20} bg="#333336">
    {["Светлая","Тёмная"].map((theme,i)=>
      <Frame name={theme} flex="col" w="hug" h="hug" gap={18} items="center">
        {["Карточка голоса","Подтверждение","Связанные голоса"].map(name=>
          <Instance of={name} name={name} mode={i?night:designMode("Тема","Светлая")}/>
        )}
      </Frame>
    )}
  </Frame>
</>
