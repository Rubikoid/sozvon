const ink = defineVars("Тема", {
  bg: "#F3F3F5", words: "#000000E0", time: "#00000047", live: "#D7E4F6", important: "#F3EEE2",
  accent: "#0A7AFF", star: "#F5B800", me: "#0758BB",
  p0: "#A33162", p1: "#804F00", p2: "#7142A1", p3: "#006837",
  p4: "#534ABD", p5: "#944407", p6: "#00617A", p7: "#A33637",
  p8: "#3A651D", p9: "#8A3485", p10: "#00665C", p11: "#655E0B"
}, {mode: "Светлая"})
const night = defineMode(ink, "Тёмная", {
  bg: "#141416", words: "#FFFFFFE6", time: "#FFFFFF47", live: "#1A2737", important: "#262315",
  accent: "#3D9BFF", star: "#FFD60A", me: "#70B3FF",
  p0: "#FF90BB", p1: "#F2C05B", p2: "#C49BFA", p3: "#65D996",
  p4: "#A6A4FF", p5: "#FFB568", p6: "#52C9E8", p7: "#FF918B",
  p8: "#A5D873", p9: "#E993EA", p10: "#54D5B9", p11: "#D9D568"
})
const people = [
  ["me","Я"], ["p10","Аня","auto"], ["p5","Илья"],
  ["p2","Собеседник 3","suggestion"], ["p3","Собеседник 4"]
]
const speech = [
  ["4:02",0,"На какое время ставим демо?"],
  ["4:05",1,"Давайте в четверг после обеда."],
  ["4:09",2,"В три у меня встреча. В четыре свободен.","live"],
  ["4:14",3,"Я тоже могу в четыре."],
  ["4:16",4,"Мне подходит."],
  ["4:18",0,"Тогда в четверг в четыре. Ань, пришлёшь ссылку?","important"],
  ["4:22",1,"Да, сейчас разошлю приглашения."],
  ["4:25",2,"А я подготовлю стенд."]
]
const font = "SF Pro"
const label = (person,size) => {
  const [key,name,status] = people[person]
  return <Frame name={name} flex="row" w="hug" h={18} items="center">
    <Text font={font} size={size} lineHeight={18} weight={600} color={ink[key]}
          textDecoration={status==="auto" ? "underline" : "none"} textDecorationStyle="dotted">
      {name + (status==="suggestion" ? " ?" : "") + (size===13 && status!=="auto" ? ":" : "")}
    </Text>
    {size===13 && status==="auto" && <Text font={font} size={13} lineHeight={18} weight={600} color={ink[key]}>:</Text>}
  </Frame>
}
return <>
  <Component name="Расшифровка" w={534} h="hug" flex="col" gap={6} p={20} rounded={12} bg={ink.bg}>
    <Frame name="Участники" flex="row" items="center" w="fill" h={32} gap={10}>
      {people.map(([key,name],i) =>
        <Frame name={name} w="hug" h={18} flex="row" items="center" gap={4}>
          {label(i,12)}
          {i===1 && <Vector name="Голос сохранён" w={11} h={11} stroke={ink[key]} strokeWidth={1.4}
            strokeCap="round" d="M1 4V7 M3 2V9 M5.5 1V10 M8 3V8 M10 4V7"/>}
        </Frame>
      )}
    </Frame>
    {speech.map(([time,person,phrase,state]) =>
      <Frame name={time} w="fill" h={30} flex="row" items="center" gap={10} px={6} rounded={7} overflow="hidden" bg={state ? ink[state] : ink.bg}>
        {state === "live" && <Frame name="Позиция" position="absolute" x={0} y={0} w={2} h={30} bg={ink.accent}/>}
        <Text name="Время" font={font} w={44} textAlign="right" size={12} lineHeight={18} fontFeatures={{tnum:true}} color={state==="live"?ink.accent:ink.time}>{time}</Text>
        <Frame name="Реплика" flex="row" w="hug" h={18} gap={4} items="center">
          {label(person,13)}
          <Text font={font} name="Речь" size={13} lineHeight={18} color={ink.words}>{phrase}</Text>
        </Frame>
        {state === "important" && <Star position="absolute" x={476} y={9} points={5} innerRadius={0.47} w={12} h={12} bg={ink.star}/>}
      </Frame>
    )}
  </Component>
  <Frame name="Имена в расшифровке" x={0} y={410} flex="row" w="hug" h="hug" bg="#303033" p={24} gap={18}>
    <Instance of="Расшифровка" name="Светлая" mode={designMode('Тема','Светлая')}/>
    <Instance of="Расшифровка" name="Тёмная" mode={night}/>
  </Frame>
</>
