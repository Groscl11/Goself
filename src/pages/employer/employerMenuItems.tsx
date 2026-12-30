import { BarChart3, Megaphone, Send, UserPlus } from 'lucide-react';

export const employerMenuItems = [
  { label: 'Usage', path: '/employer', icon: <BarChart3 className="w-5 h-5" /> },
  { label: 'Invite staff', path: '/employer/invite', icon: <UserPlus className="w-5 h-5" /> },
  { label: 'Announcements', path: '/employer/announcements', icon: <Megaphone className="w-5 h-5" /> },
  { label: 'Request brands', path: '/employer/requests', icon: <Send className="w-5 h-5" /> },
];
