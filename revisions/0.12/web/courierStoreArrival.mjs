export function ownCourierArrival(order,delivery,row,clock){
 if(!row||!order||order.status!=='accepted'||!['ready','preparing'].includes(order.preparation_status)||delivery?.logistics_provider!=='loja'||!['atribuida','aceita'].includes(delivery.status)||delivery.id!==row.delivery_id||delivery.courier_id!==row.courier_id||order.id!==row.order_id)return null;
 const time=Date.parse(row.arrived_at);
 if(!Number.isFinite(time)||!Number.isFinite(clock)||time>clock+5000)return null;
 const seconds=Math.max(0,Math.floor((clock-time)/1000));
 return {time,elapsed:seconds<60?seconds+'s':Math.floor(seconds/60)+'min '+String(seconds%60).padStart(2,'0')+'s'};
}
